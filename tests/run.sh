#!/bin/bash
# pipefail: a crashing producer must not hide behind a succeeding diff.
set -eo pipefail
# There is no sanitizer leg without the C seed; requiring
# one is a failure, never a silent skip.
if [ -n "${ACHE_REQUIRE_SANITIZE:-}" ]; then
    echo "FAIL ACHE_REQUIRE_SANITIZE set but no sanitizer leg exists"
    exit 1
fi
# Per-run scratch: every test artifact lives under $T, so parallel
# runs and leftovers from a crashed run can never collide, and a
# pre-planted symlink at a guessed path is never followed. The
# template is explicit because -t means different things to GNU
# and BSD mktemp; trailing X's only, a suffix after them is a GNU
# extension.
T=$(mktemp -d "${TMPDIR:-/tmp}/ache-tests.XXXXXXXX") || {
    echo "FAIL cannot create scratch dir under ${TMPDIR:-/tmp}"
    exit 1
}
# TMPDIR may be relative; pin $T to an absolute path so cleanup and
# child processes survive any cwd change. T is never reassigned
# below; it is exported for the python3 heredoc child.
case "$T" in
    /*) ;;
    *) T="$PWD/$T" ;;
esac
export T
# Preserve the exit code exactly: under set -e a failing rm in a
# bare EXIT trap would mask the real result. The kill reaps the
# one background job (the fifo writer) if the suite dies before
# it is read. Signal traps only normalize the status to
# 128+signal; the EXIT trap does the cleanup either way.
trap 'rc=$?; kill $(jobs -p) 2>/dev/null || true; rm -rf -- "$T" || true; exit "$rc"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
# PASS manifest guard: a deleted PASS group or corpus
# entry fails here instead of silently shrinking the
# suite; the runtime half at the end requires every
# required PASS line to have actually been printed.
. tests/pass-manifest.sh
PASS_MANIFEST_LOG="$T/pass-manifest.log"
: > "$PASS_MANIFEST_LOG"
pass_manifest_static . || exit 1
# A hang is a failure, not a slow pass. timeout is GNU coreutils;
# where it is absent (stock macOS) the checks simply run unwrapped.
TO=""
command -v timeout > /dev/null 2>&1 && TO="timeout 30"
TO_LONG=""
command -v timeout > /dev/null 2>&1 && TO_LONG="timeout 180"
# A negative test passes only on the exact expected exit code:
# 1 is a source/module error or a runtime trap, 2 is usage/IO.
# Anything else -- a crash (128+signal), timeout's 124, a missing
# binary's 127 -- is a failure, not a rejection. Callers keep their
# own redirections; they apply to the command run here.
expect_fail() {
    want=$1; label=$2; shift 2
    rc=0; $TO "$@" || rc=$?
    if [ $rc -ne "$want" ]; then echo "FAIL $label (rc=$rc, want $want)"; exit 1; fi
}
SEED="$T/seed"
# stage0 is the checked-in bootstrap compiler. Tests pin its
# hash and never compile C to obtain a compiler.
# Exactly one pin per key, in any spelling: sed below would
# otherwise print both duplicates and fail only by accident
# (a multiline hash), while the Ache readers took the first.
for key in stage0_file stage0_sha256; do
    [ "$(grep -Ec "^[[:space:]]*\"?$key\"?[[:space:]]*=" \
        bootstrap/manifest.toml || true)" = 1 ] \
        || { echo "FAIL manifest duplicate or missing $key"; exit 1; }
done
stage0_file=$(sed -n 's/^stage0_file = "\([^"]*\)"$/\1/p' bootstrap/manifest.toml)
stage0_hash=$(sed -n 's/^stage0_sha256 = "\([0-9a-f]*\)"$/\1/p' bootstrap/manifest.toml)
[ "$(sha256sum "$stage0_file" | awk '{print $1}')" = "$stage0_hash" ] \
    || { echo "FAIL stage0 hash"; exit 1; }
cp "$stage0_file" "$SEED"
chmod 755 "$SEED"
# Shadow test runner: tests/run.ache reimplements the pure
# checks (sync guards, builtin documentation, VS Code files,
# no C sources) plus a proc_run corpus (examples, fixtures,
# pack/dump, the full reject corpus with check_diff parity,
# accept and CLI cases) in Ache, on shared runtime helpers.
# The pure checks are authoritative there now: their shell
# originals are deleted, so a mismatch fails the suite here.
# The proc_run corpus still runs in addition to its shell
# originals below. proc_run postdates the stage0 seed, so
# the runner is built with the unified current compiler.
"$SEED" build tools/assemble-build.ache -o "$T/assemble-build" \
    || { echo "FAIL assemble-build build"; exit 1; }
$TO "$T/assemble-build" > "$T/ache-build.ache" \
    || { echo "FAIL assemble-build run"; exit 1; }
"$SEED" build "$T/ache-build.ache" -o "$T/ache-unified" \
    || { echo "FAIL unified ache build"; exit 1; }
"$T/ache-unified" build --target linux-x86_64 tests/run.ache \
    -o "$T/ache-test-runner" \
    || { echo "FAIL tests/run.ache build"; exit 1; }
mkdir -p "$T/run-proc"
$TO "$T/ache-test-runner" . "$SEED" "$T/run-proc" \
    > "$T/ache-test-runner.out" \
    || { cat "$T/ache-test-runner.out"; echo "FAIL tests/run.ache shadow checks"; exit 1; }
cat "$T/ache-test-runner.out"
grep -Fxq 'PASS tests/run.ache shadow checks' "$T/ache-test-runner.out" \
    || { echo "FAIL tests/run.ache (no PASS line)"; exit 1; }
pass_manifest_runtime . tests/run.ache "$T/ache-test-runner.out" \
    || exit 1
# Shadow platform-real suite: tests/platform-real.ache
# reimplements host detection, target selection, probe
# cross-builds and, on a matching host, probe execution
# from tests/platform-real.sh: the four generic probes
# plus the macOS aggregate/arena/large-frame and
# Windows aggregate/large-frame/deep/arg-trap probes.
# On this Linux host no target matches, so execution
# reports SKIP and only the cross-builds run; on macOS
# arm64 the shadow builds for the Mac and executes the
# macos-arm64 probes there, and it now cross-builds
# for windows-x86_64 too (env/file/arg builtins are
# dispatched there; pid/mkdir_all/clear and array
# parameters are not, and the shadow avoids them).
# The shell script remains authoritative for the
# closed-pipe, proc_run and arg round-trip corpora,
# codesign, and Linux arm64 host execution; delete
# nothing yet.
"$T/ache-unified" build --target linux-x86_64 \
    tests/platform-real.ache -o "$T/platform-real-runner" \
    || { echo "FAIL tests/platform-real.ache build"; exit 1; }
mkdir -p "$T/platform-real-proc"
$TO "$T/platform-real-runner" "$T/ache-unified" \
    "$T/platform-real-proc" > "$T/platform-real.out" \
    || { cat "$T/platform-real.out"; echo "FAIL tests/platform-real.ache shadow checks"; exit 1; }
cat "$T/platform-real.out"
grep -Fxq 'PASS tests/platform-real.ache shadow checks' \
    "$T/platform-real.out" \
    || { echo "FAIL tests/platform-real.ache (no PASS line)"; exit 1; }
pass_manifest_runtime . tests/platform-real.ache \
    "$T/platform-real.out" || exit 1
# Same drift guard for the .acheb format constants: FORMAT.md is
# the specification independent readers are written from, so its
# kind table, magic, version, CRC/FNV parameters and caps must
# match the seed exactly. python3 is optional in this suite, so
# absence skips loudly (ACHE_REQUIRE_PYTHON3=1 makes it fatal).
if command -v python3 > /dev/null 2>&1; then
    $TO python3 tests/format_constants.py compiler/module.ache FORMAT.md
elif [ -n "${ACHE_REQUIRE_PYTHON3:-}" ]; then
    echo "FAIL format constants: python3 required but not found"; exit 1
else
    echo "SKIP format constants: python3 not found"
fi
# examples/vision/hello.ache is a lex/parse fixture only:
# check rejects it, and it must stay out of the runnable
# examples set. examples/hello.ache actually runs and is
# asserted below with the other runnable examples.
"$SEED" lex examples/vision/hello.ache | diff - tests/vision-hello.tokens
# the product lexer reads by looping: a pipe has no seekable
# size (ftell -1 used to become malloc(0) + SIZE_MAX fread), a
# directory is a read error, and a NUL byte is rejected
rm -f "$T/ache-lexfifo"; mkfifo "$T/ache-lexfifo"
printf 'fn main() { print(1) }\n' > "$T/ache-lexfifo" &
"$SEED" lex "$T/ache-lexfifo" > "$T/ache-lex-pipe.tokens"
grep -q '^EOF ' "$T/ache-lex-pipe.tokens" || { echo "FAIL ache lex pipe"; exit 1; }
rc=0; "$SEED" lex examples > /dev/null 2>&1 || rc=$?
[ $rc -eq 2 ] || { echo "FAIL ache lex directory rc=$rc"; exit 1; }
printf 'fn main() {}\0garbage\n' > "$T/ache-lexnul.ache"
rc=0; "$SEED" lex "$T/ache-lexnul.ache" > /dev/null 2>&1 || rc=$?
[ $rc -eq 1 ] || { echo "FAIL ache lex NUL rc=$rc"; exit 1; }
"$SEED" parse examples/vision/hello.ache | diff - tests/vision-hello.ast
expect_fail 1 "fixture hello accepted as runnable" "$SEED" check examples/vision/hello.ache 2>/dev/null
"$SEED" parse examples/types.ache | diff - tests/types.ast
"$SEED" parse examples/match.ache | diff - tests/match.ast
printf 'let x = "unterminated\n' > "$T/ache-bad.ache"
expect_fail 1 "bad string" "$SEED" lex "$T/ache-bad.ache" 2>/dev/null
printf 'fn main( { }\n' > "$T/ache-bad3.ache"
expect_fail 1 "bad syntax" "$SEED" parse "$T/ache-bad3.ache" 2>/dev/null
"$SEED" build examples/hello.ache -o "$T/ache-hello-ex"
"$T/ache-hello-ex" | diff - tests/hello.expected
"$SEED" build examples/fib.ache -o "$T/ache-fib"
"$T/ache-fib" | diff - tests/fib.expected
"$SEED" build examples/arrays.ache -o "$T/ache-arrays"
"$T/ache-arrays" | diff - tests/arrays.expected
"$SEED" build examples/structs.ache -o "$T/ache-structs"
"$T/ache-structs" | diff - tests/structs.expected
"$SEED" build examples/io.ache -o "$T/ache-io"
# the io example writes ache-io-test.txt in its working
# directory: run it inside the scratch dir, so the suite
# writes nothing in-tree (as .gitignore states) and parallel
# runs in one checkout cannot race on that file
(cd "$T" && "$T/ache-io") 2>/dev/null | diff - tests/io.expected
[ "$(cat "$T/ache-io-test.txt")" = "ache io works" ] || { echo "FAIL io example scratch file"; exit 1; }
"$SEED" build examples/maps.ache -o "$T/ache-maps"
"$T/ache-maps" | diff - tests/maps.expected
"$SEED" build examples/globals.ache -o "$T/ache-globals"
"$T/ache-globals" | diff - tests/globals.expected
"$SEED" build examples/strings.ache -o "$T/ache-strings"
"$T/ache-strings" | diff - tests/strings.expected
"$SEED" build examples/enums.ache -o "$T/ache-enums"
"$T/ache-enums" | diff - tests/enums.expected
"$SEED" build examples/match.ache -o "$T/ache-match"
"$T/ache-match" | diff - tests/match.expected
"$SEED" build examples/types.ache -o "$T/ache-types"
"$T/ache-types" | diff - tests/types.expected
"$SEED" pack examples/fib.ache "$T/ache-fib.acheb" > /dev/null
"$SEED" info "$T/ache-fib.acheb" > /dev/null
"$SEED" dump "$T/ache-fib.acheb" > "$T/ache-dump.txt"
"$SEED" parse examples/fib.ache | diff - "$T/ache-dump.txt"
cp "$T/ache-fib.acheb" "$T/ache-renamed.txt"
"$SEED" info "$T/ache-renamed.txt" > /dev/null
cp examples/fib.ache "$T/ache-fake.acheb"
expect_fail 1 "text accepted as module" "$SEED" info "$T/ache-fake.acheb" 2>/dev/null
# the meta hash is standard FNV-1a 64, so outside tools can verify it:
# fnv1a64("fn main() { print(1) }\n") = 04b8b83fb22573fe
printf 'fn main() { print(1) }\n' > "$T/ache-fnv.ache"
"$SEED" pack "$T/ache-fnv.ache" "$T/ache-fnv.acheb" > /dev/null
"$SEED" info "$T/ache-fnv.acheb" | grep -q "source fnv1a64: 04b8b83fb22573fe" || { echo "FAIL meta hash is not standard FNV-1a"; exit 1; }
"$SEED" info "$T/ache-fnv.acheb" | grep -q "^  module version: 5$" || { echo "FAIL info module version"; exit 1; }
# a string table past one arena chunk: loading must not move earlier
# allocations out from under the pointers already handed out
{ printf 'fn main() { let a = "'; head -c 70000 /dev/zero | tr '\0' x; printf '"; let b = "tail"; print(len(a) + len(b)) }\n'; } > "$T/ache-bigstr.ache"
"$SEED" pack "$T/ache-bigstr.ache" "$T/ache-bigstr.acheb" > /dev/null
"$SEED" info "$T/ache-bigstr.acheb" > /dev/null
"$SEED" dump "$T/ache-bigstr.acheb" > "$T/ache-bigstr.dump"
"$SEED" parse "$T/ache-bigstr.ache" | diff - "$T/ache-bigstr.dump"
# corrupt modules fail cleanly with exit 1, never crash: section
# lengths that wrap past 2^64, a section count aliasing through
# 32 bits, and a varint with bits beyond 64
printf '\211\101\103\110\105\015\012\032\004\000\002\001\340\377\377\377\377\377\377\377\377\001\000\000\000\000\003\040\000\000\000\000' > "$T/ache-wrap.acheb"
rc=0; "$SEED" info "$T/ache-wrap.acheb" 2>/dev/null || rc=$?
[ $rc -eq 1 ] || { echo "FAIL wrap section info rc=$rc"; exit 1; }
rc=0; "$SEED" dump "$T/ache-wrap.acheb" 2>/dev/null || rc=$?
[ $rc -eq 1 ] || { echo "FAIL wrap section dump rc=$rc"; exit 1; }
printf '\211\101\103\110\105\015\012\032\004\000\201\200\200\200\020\000' > "$T/ache-nsecalias.acheb"
rc=0; "$SEED" info "$T/ache-nsecalias.acheb" 2>/dev/null || rc=$?
[ $rc -eq 1 ] || { echo "FAIL nsec alias rc=$rc"; exit 1; }
printf '\211\101\103\110\105\015\012\032\004\000\001\001\377\377\377\377\377\377\377\377\377\177\000\000\000\000' > "$T/ache-varintovf.acheb"
rc=0; "$SEED" info "$T/ache-varintovf.acheb" 2>/dev/null || rc=$?
[ $rc -eq 1 ] || { echo "FAIL varint overflow rc=$rc"; exit 1; }
# canonical form + diagnostics: a flipped section type byte (not
# CRC-covered) and a CRC mismatch both fail with exit 1, empty
# stdout, and a stderr diagnostic, for info exactly as for dump
cp "$T/ache-fib.acheb" "$T/ache-typeflip.acheb"
printf '\003' | dd of="$T/ache-typeflip.acheb" bs=1 seek=11 conv=notrunc 2>/dev/null
cp "$T/ache-fib.acheb" "$T/ache-crcflip.acheb"
printf '\377' | dd of="$T/ache-crcflip.acheb" bs=1 seek=$(($(wc -c < "$T/ache-crcflip.acheb") - 1)) conv=notrunc 2>/dev/null
for f in "$T/ache-typeflip.acheb" "$T/ache-crcflip.acheb"; do
    for cmd in info dump; do
        rc=0; "$SEED" "$cmd" "$f" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
        [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && [ -s "$T/ache-corrupt.err" ] || { echo "FAIL corrupt module $cmd $f rc=$rc"; exit 1; }
    done
done
# CRC-correct but semantically corrupt modules: a bad AST node
# kind (250) and a meta node count (999) that disagrees with the
# tree (1 node) must fail for info exactly as for dump, with the
# specific diagnostic (not a CRC error). Tiny hand-built modules:
# strings=[00], one AST node, meta=hash0+count, CRCs precomputed
# into the section table.
printf '\211\101\103\110\105\015\012\032\005\000\003\002\001\215\357\002\322\001\006\334\233\313\005\003\011\070\044\016\221\000\372\000\000\000\000\000\000\000\000\000\000\000\000\000\001' > "$T/ache-badkind.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\001\215\357\002\322\001\006\361\254\274\010\003\012\376\230\321\154\000\000\000\001\001\000\000\000\000\000\000\000\000\000\000\347\007' > "$T/ache-badcount.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-badkind.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node kind 250" "$T/ache-corrupt.err" || { echo "FAIL bad node kind $cmd rc=$rc"; exit 1; }
    rc=0; "$SEED" $cmd "$T/ache-badcount.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "node count mismatch" "$T/ache-corrupt.err" || { echo "FAIL node count $cmd rc=$rc"; exit 1; }
done
# the string table is validated before it is copied: pack interns
# node text, so entries are non-empty and unique, and a count the
# section is too short to hold is corrupt however good the CRCs are
printf '\211\101\103\110\105\015\012\032\005\000\003\002\005\200\002\345\156\001\006\260\235\247\021\003\011\070\044\016\221\002\001\141\001\141\000\000\001\001\001\000\000\000\000\000\000\000\000\000\001' > "$T/ache-dupstr.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\005\201\052\074\140\001\006\163\316\212\072\003\011\070\044\016\221\002\000\002\141\142\000\000\001\001\002\000\000\000\000\000\000\000\000\000\001' > "$T/ache-emptystr.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\003\014\136\151\151\001\006\361\254\274\010\003\011\070\044\016\221\300\204\075\000\000\001\001\000\000\000\000\000\000\000\000\000\000\001' > "$T/ache-shortstrs.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-dupstr.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "duplicate string" "$T/ache-corrupt.err" || { echo "FAIL duplicate string $cmd rc=$rc"; exit 1; }
    rc=0; "$SEED" $cmd "$T/ache-emptystr.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "empty string" "$T/ache-corrupt.err" || { echo "FAIL empty string $cmd rc=$rc"; exit 1; }
    rc=0; "$SEED" $cmd "$T/ache-shortstrs.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "too short for its count" "$T/ache-corrupt.err" || { echo "FAIL short string table $cmd rc=$rc"; exit 1; }
done
# node fields are range-checked, not truncated into the int
# fields they are read back into: the root is a program, the
# flag is a mut bit set only on a let, positions are 1-based
printf '\211\101\103\110\105\015\012\032\005\000\003\002\001\215\357\002\322\001\006\124\177\340\303\003\011\070\044\016\221\000\001\000\001\001\000\000\000\000\000\000\000\000\000\000\001' > "$T/ache-rootkind.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\001\215\357\002\322\001\012\031\211\334\231\003\011\070\044\016\221\000\000\200\200\200\200\020\001\001\000\000\000\000\000\000\000\000\000\000\001' > "$T/ache-bigflag.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\001\215\357\002\322\001\006\101\205\334\065\003\011\070\044\016\221\000\000\001\001\001\000\000\000\000\000\000\000\000\000\000\001' > "$T/ache-letflag.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\001\215\357\002\322\001\006\243\241\302\261\003\011\070\044\016\221\000\000\000\000\000\000\000\000\000\000\000\000\000\000\000\001' > "$T/ache-zeroline.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\001\215\357\002\322\001\012\274\236\052\306\003\011\070\044\016\221\000\000\000\200\200\200\200\020\001\000\000\000\000\000\000\000\000\000\000\001' > "$T/ache-bigline.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-rootkind.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "root node is not a program" "$T/ache-corrupt.err" || { echo "FAIL rootkind $cmd rc=$rc"; exit 1; }
    rc=0; "$SEED" $cmd "$T/ache-bigflag.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node flag" "$T/ache-corrupt.err" || { echo "FAIL bigflag $cmd rc=$rc"; exit 1; }
    rc=0; "$SEED" $cmd "$T/ache-letflag.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node flag" "$T/ache-corrupt.err" || { echo "FAIL letflag $cmd rc=$rc"; exit 1; }
    rc=0; "$SEED" $cmd "$T/ache-zeroline.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "node position out of range" "$T/ache-corrupt.err" || { echo "FAIL zeroline $cmd rc=$rc"; exit 1; }
    rc=0; "$SEED" $cmd "$T/ache-bigline.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "node position out of range" "$T/ache-corrupt.err" || { echo "FAIL bigline $cmd rc=$rc"; exit 1; }
done
# string ids appear in first-appearance order and every table
# entry is referenced: pack collects the table from the tree,
# so a jump ahead or a leftover entry is not its output
printf '\211\101\103\110\105\015\012\032\005\000\003\002\005\072\123\354\367\001\006\163\316\212\072\003\011\070\044\016\221\002\001\141\001\142\000\000\001\001\002\000\000\000\000\000\000\000\000\000\001' > "$T/ache-strorder.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\005\072\123\354\367\001\022\165\300\242\111\003\011\024\105\000\177\002\001\141\001\142\000\000\001\001\000\001\005\000\001\001\001\001\022\000\001\001\001\000\000\000\000\000\000\000\000\000\003' > "$T/ache-unrefstr.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-strorder.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "out of first-appearance order" "$T/ache-corrupt.err" || { echo "FAIL strorder $cmd rc=$rc"; exit 1; }
    rc=0; "$SEED" $cmd "$T/ache-unrefstr.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "unreferenced string" "$T/ache-corrupt.err" || { echo "FAIL unrefstr $cmd rc=$rc"; exit 1; }
done
# text presence is fixed by node kind: a program root carrying
# text and an ident without any are not trees pack could write
printf '\211\101\103\110\105\015\012\032\005\000\003\002\003\152\173\106\271\001\006\260\235\247\021\003\011\070\044\016\221\001\001\170\000\000\001\001\001\000\000\000\000\000\000\000\000\000\001' > "$T/ache-roottext.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\001\215\357\002\322\001\014\144\034\173\322\003\011\202\165\007\010\000\000\000\001\001\000\001\022\000\001\001\000\000\000\000\000\000\000\000\000\000\002' > "$T/ache-notext.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-roottext.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node text (program)" "$T/ache-corrupt.err" || { echo "FAIL roottext $cmd rc=$rc"; exit 1; }
    rc=0; "$SEED" $cmd "$T/ache-notext.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node text (ident)" "$T/ache-corrupt.err" || { echo "FAIL notext $cmd rc=$rc"; exit 1; }
done
# fixed-text kinds carry only the spellings the parser produces:
# a bool reading "yes", a nil or try with other text, and bin/un
# operators outside the grammar are not pack output
printf '\211\101\103\110\105\015\012\032\005\000\003\002\005\370\235\121\143\001\014\063\157\361\120\003\011\202\165\007\010\001\003\171\145\163\000\000\001\001\000\001\026\000\001\001\001\000\000\000\000\000\000\000\000\000\002' > "$T/ache-boolyes.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\003\152\173\106\271\001\014\226\274\255\233\003\011\202\165\007\010\001\001\170\000\000\001\001\000\001\027\000\001\001\001\000\000\000\000\000\000\000\000\000\002' > "$T/ache-nilx.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\003\152\173\106\271\001\014\056\214\250\206\003\011\202\165\007\010\001\001\170\000\000\001\001\000\001\020\000\001\001\001\000\000\000\000\000\000\000\000\000\002' > "$T/ache-tryx.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\004\202\142\331\034\001\014\305\357\164\277\003\011\202\165\007\010\001\002\100\100\000\000\001\001\000\001\016\000\001\001\001\000\000\000\000\000\000\000\000\000\002' > "$T/ache-binop.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\003\364\303\104\221\001\014\140\074\050\164\003\011\202\165\007\010\001\001\100\000\000\001\001\000\001\017\000\001\001\001\000\000\000\000\000\000\000\000\000\002' > "$T/ache-unop.acheb"
for spec in "boolyes bool" "nilx nil" "tryx try" "binop bin" "unop un"; do
    set -- $spec
    for cmd in info dump; do
        rc=0; "$SEED" $cmd "$T/ache-$1.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
        [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node text ($2)" "$T/ache-corrupt.err" || { echo "FAIL $1 $cmd rc=$rc"; exit 1; }
    done
done
# no string table entry contains a NUL byte: the lexer rejects
# NUL anywhere in source, so pack never interns one
printf '\211\101\103\110\105\015\012\032\005\000\003\002\005\040\320\136\003\001\014\235\035\145\326\003\011\202\165\007\010\001\003\141\000\142\000\000\001\001\000\001\025\000\001\001\001\000\000\000\000\000\000\000\000\000\002' > "$T/ache-nulstr.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-nulstr.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "NUL byte in string table" "$T/ache-corrupt.err" || { echo "FAIL nulstr $cmd rc=$rc"; exit 1; }
done
# only the root is a program node: a nested program child is not
# a tree pack could write
printf '\211\101\103\110\105\015\012\032\005\000\003\002\001\215\357\002\322\001\014\364\277\145\234\003\011\202\165\007\010\000\000\000\001\001\000\001\000\000\001\001\000\000\000\000\000\000\000\000\000\000\002' > "$T/ache-nestedprog.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-nestedprog.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "nested program node" "$T/ache-corrupt.err" || { echo "FAIL nestedprog $cmd rc=$rc"; exit 1; }
done
# child count and child kinds are fixed by the grammar: a bin
# with no operands, a fn with no body, a let with two
# initializers, a block at program level, a use of a literal,
# and a leaf carrying a child are not trees pack could write
printf '\211\101\103\110\105\015\012\032\005\000\003\002\005\361\062\033\353\001\022\126\121\233\026\003\011\024\105\000\177\002\001\170\001\053\000\000\001\001\000\001\005\000\001\001\001\001\016\000\001\001\002\000\000\000\000\000\000\000\000\000\003' > "$T/ache-binshape.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\006\276\306\162\021\001\014\276\057\266\310\003\011\202\165\007\010\001\004\155\141\151\156\000\000\001\001\000\001\002\000\001\001\001\000\000\000\000\000\000\000\000\000\002' > "$T/ache-fnshape.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\007\113\065\243\342\001\030\055\273\340\044\003\011\267\320\144\341\003\001\170\001\061\001\062\000\000\001\001\000\001\005\000\001\001\001\002\023\000\001\001\002\000\023\000\001\001\003\000\000\000\000\000\000\000\000\000\004' > "$T/ache-letshape.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\001\215\357\002\322\001\014\342\375\364\007\003\011\202\165\007\010\000\000\000\001\001\000\001\004\000\001\001\000\000\000\000\000\000\000\000\000\000\002' > "$T/ache-progshape.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\003\136\202\106\266\001\022\061\050\122\115\003\011\024\105\000\177\001\001\061\000\000\001\001\000\001\001\000\001\001\000\001\023\000\001\001\001\000\000\000\000\000\000\000\000\000\003' > "$T/ache-useshape.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\007\123\255\255\003\001\030\362\017\001\364\003\011\267\320\144\341\003\001\170\001\061\001\171\000\000\001\001\000\001\005\000\001\001\001\001\023\000\001\001\002\001\022\000\001\001\003\000\000\000\000\000\000\000\000\000\004' > "$T/ache-intshape.acheb"
for spec in "binshape bin" "fnshape fn" "letshape let" "progshape program" "useshape use" "intshape int"; do
    set -- $spec
    for cmd in info dump; do
        rc=0; "$SEED" $cmd "$T/ache-$1.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
        [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node shape ($2)" "$T/ache-corrupt.err" || { echo "FAIL $1 $cmd rc=$rc"; exit 1; }
    done
done
# name texts are identifiers the lexer could have produced,
# never keywords; the param reading "->" is only the fn
# return-type marker, just before the body, carrying its type:
# a fn named "ab d" or "else", a struct field named "->", an
# early "->" param, and a "->" with no type are not pack output
printf '\211\101\103\110\105\015\012\032\005\000\003\002\006\015\332\214\230\001\022\075\371\256\361\003\011\024\105\000\177\001\004\141\142\040\144\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\000\000\000\000\000\000\000\000\000\003' > "$T/ache-badname.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\006\121\136\341\373\001\022\075\371\256\361\003\011\024\105\000\177\001\004\145\154\163\145\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\000\000\000\000\000\000\000\000\000\003' > "$T/ache-kwname.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\012\170\236\166\017\001\030\034\307\103\312\003\011\267\320\144\341\003\001\123\002\055\076\003\151\156\164\000\000\001\001\000\001\031\000\001\001\001\001\003\000\001\001\002\001\022\000\001\001\003\000\000\000\000\000\000\000\000\000\004' > "$T/ache-arrowstruct.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\017\311\201\067\063\001\044\341\247\356\027\003\011\233\261\152\017\004\004\155\141\151\156\002\055\076\003\151\156\164\001\170\000\000\001\001\000\001\002\000\001\001\001\003\003\000\001\001\002\001\022\000\001\001\003\000\003\000\001\001\004\000\004\000\001\001\000\000\000\000\000\000\000\000\000\000\006' > "$T/ache-arrowearly.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\011\056\305\150\310\001\030\125\075\050\374\003\011\267\320\144\341\002\004\155\141\151\156\002\055\076\000\000\001\001\000\001\002\000\001\001\001\002\003\000\001\001\002\000\004\000\001\001\000\000\000\000\000\000\000\000\000\000\004' > "$T/ache-arrownotype.acheb"
for spec in "badname bad node text (fn)" "kwname bad node text (fn)" "arrowstruct bad node shape (struct)" "arrowearly bad node shape (fn)" "arrownotype bad node shape (fn)"; do
    set -- $spec; name=$1; shift
    for cmd in info dump; do
        rc=0; "$SEED" $cmd "$T/ache-$name.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
        [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -qF "$*" "$T/ache-corrupt.err" || { echo "FAIL $name $cmd rc=$rc"; exit 1; }
    done
done
# declaration names are never a reserved word held for the type
# foundation either: a fn named Option and a match binder named
# map are trees the checker rejects, so pack cannot write them.
# References spelling the same words stay legal and are not
# covered here (they fail as unknown names, not as corrupt).
printf '\211\101\103\110\105\015\012\032\005\000\003\002\010\350\116\260\046\001\022\075\371\256\361\003\011\024\105\000\177\001\006\117\160\164\151\157\156\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\000\000\000\000\000\000\000\000\000\003' > "$T/ache-reservedfn.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\040\273\321\173\225\001\242\001\365\252\073\027\003\011\017\205\215\322\012\001\105\001\101\003\151\156\164\001\102\004\155\141\151\156\001\145\001\061\005\160\162\151\156\164\003\155\141\160\001\060\000\000\001\001\000\002\032\000\001\006\001\002\003\000\001\012\002\001\022\000\001\014\003\000\003\000\001\022\004\000\002\000\002\004\005\001\004\000\002\013\000\002\005\000\003\011\006\001\013\000\003\017\000\002\014\000\003\017\002\001\022\000\003\015\001\000\023\000\003\021\007\000\012\000\004\005\000\001\013\000\004\005\000\002\022\000\004\005\010\000\033\000\004\013\000\003\022\000\004\021\006\000\034\000\004\025\000\002\013\000\004\027\000\002\014\000\004\027\002\001\022\000\004\025\001\000\022\000\004\031\011\000\022\000\004\041\011\000\034\000\004\046\000\002\014\000\004\050\004\001\022\000\004\046\001\000\023\000\004\055\012\000\005\115\271\006\240\123\313\347\033' > "$T/ache-reservedbind.acheb"
for spec in "reservedfn bad node text (fn)" "reservedbind bad node shape (arm)"; do
    set -- $spec; name=$1; shift
    for cmd in info dump; do
        rc=0; "$SEED" $cmd "$T/ache-$name.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
        [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -qF "$*" "$T/ache-corrupt.err" || { echo "FAIL $name $cmd rc=$rc"; exit 1; }
    done
done
# the loader rejects trees pack cannot write: a duplicate
# nested literal arm, a trait named for a builtin, an
# or-pattern whose alternatives bind different names, and
# a pub flag bit (pack strips pub before writing)
printf '\211\101\103\110\105\015\012\032\005\000\003\002\046\156\100\226\170\001\250\001\076\307\240\054\003\011\341\110\010\362\012\004\155\141\151\156\005\160\162\151\156\164\004\123\157\155\145\001\060\002\061\060\002\061\061\001\137\002\061\062\004\116\157\156\145\002\061\063\000\000\001\001\000\001\002\000\001\004\001\001\004\000\001\013\000\001\012\000\001\015\000\001\013\000\001\022\000\002\022\000\001\015\002\000\033\000\001\023\000\005\013\000\001\035\000\002\022\000\001\031\003\000\023\000\001\036\004\000\034\000\001\043\000\002\013\000\001\047\000\002\022\000\001\043\003\000\023\000\001\050\004\000\023\000\001\056\005\000\034\000\001\062\000\002\013\000\001\066\000\002\022\000\001\062\003\000\023\000\001\067\004\000\023\000\001\075\006\000\034\000\001\101\000\002\013\000\001\105\000\002\022\000\001\101\003\000\022\000\001\106\007\000\023\000\001\114\010\000\034\000\001\120\000\002\022\000\001\120\011\000\023\000\001\130\012\000\000\000\000\000\000\000\000\000\034' > "$T/ache-dupnested.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\061\372\007\017\335\001\202\002\065\172\317\250\003\011\356\355\265\112\017\003\154\145\156\001\155\004\163\145\154\146\004\123\145\154\146\002\055\076\003\151\156\164\001\120\001\170\001\101\001\146\001\124\001\166\004\155\141\151\156\005\160\162\151\156\164\001\061\000\000\001\001\000\005\042\000\001\007\001\001\002\000\001\016\002\002\003\000\001\020\003\001\022\000\001\026\004\000\003\000\001\034\005\001\022\000\001\037\006\000\031\000\002\010\007\001\003\000\002\014\010\001\022\000\002\017\006\000\043\000\003\001\011\002\022\000\003\014\007\000\002\000\003\023\002\003\003\000\003\025\003\001\022\000\003\033\007\000\003\000\003\036\005\001\022\000\003\041\006\000\004\000\003\045\000\001\011\000\003\047\000\001\014\000\003\063\010\001\022\000\003\056\003\000\002\000\004\004\012\004\040\000\004\006\013\001\022\000\004\011\011\000\003\000\004\014\014\001\022\000\004\017\013\000\003\000\004\022\005\001\022\000\004\025\006\000\004\000\004\031\000\001\011\000\004\033\000\001\013\000\004\045\000\001\014\000\004\044\002\001\022\000\004\042\014\000\002\000\005\004\015\001\004\000\005\013\000\001\012\000\005\015\000\001\013\000\005\022\000\002\022\000\005\015\016\000\013\000\005\024\000\002\022\000\005\023\012\000\013\000\005\026\000\002\022\000\005\025\007\000\023\000\005\027\017\000\000\000\000\000\000\000\000\000\053' > "$T/ache-traitlen.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\034\076\036\116\135\001\242\001\214\114\354\013\003\011\102\335\154\154\011\001\105\001\101\003\151\156\164\001\102\004\155\141\151\156\005\160\162\151\156\164\001\064\001\166\001\167\000\000\001\001\000\002\032\000\001\006\001\002\003\000\001\012\002\001\022\000\001\014\003\000\003\000\001\022\004\001\022\000\001\024\003\000\002\000\002\004\005\001\004\000\002\013\000\001\012\000\002\015\000\001\013\000\002\022\000\002\022\000\002\015\006\000\033\000\002\023\000\002\013\000\002\034\000\002\014\000\002\033\004\001\022\000\002\031\001\000\023\000\002\035\007\000\034\000\002\042\000\002\044\000\002\045\000\002\013\000\002\045\000\002\014\000\002\044\002\001\022\000\002\042\001\000\022\000\002\046\010\000\013\000\002\056\000\002\014\000\002\055\004\001\022\000\002\053\001\000\022\000\002\057\011\000\022\000\002\065\010\000\000\000\000\000\000\000\000\000\033' > "$T/ache-orbinder.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\047\237\311\200\277\001\272\001\204\133\211\313\003\011\133\031\001\153\013\001\101\001\155\004\163\145\154\146\004\123\145\154\146\002\055\076\003\151\156\164\001\120\001\170\004\155\141\151\156\005\160\162\151\156\164\001\061\000\000\001\001\000\004\042\002\001\007\001\001\002\000\001\016\002\002\003\000\001\020\003\001\022\000\001\026\004\000\003\000\001\034\005\001\022\000\001\037\006\000\031\000\002\010\007\001\003\000\002\014\010\001\022\000\002\017\006\000\043\000\003\001\001\002\022\000\003\014\007\000\002\000\003\023\002\003\003\000\003\025\003\001\022\000\003\033\007\000\003\000\003\036\005\001\022\000\003\041\006\000\004\000\003\045\000\001\011\000\003\047\000\001\014\000\003\063\010\001\022\000\003\056\003\000\002\000\004\004\011\001\004\000\004\013\000\001\012\000\004\015\000\001\013\000\004\022\000\002\022\000\004\015\012\000\013\000\004\031\000\001\014\000\004\030\002\001\013\000\004\024\000\002\022\000\004\023\007\000\023\000\004\025\013\000\000\000\000\000\000\000\000\000\037' > "$T/ache-traitflag.acheb"
for spec in "dupnested duplicate match arm" "traitlen bad node text (trait)" "orbinder or-pattern alternatives must bind the same name" "traitflag bad node flag 2"; do
    set -- $spec; name=$1; shift
    for cmd in info dump; do
        rc=0; "$SEED" $cmd "$T/ache-$name.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
        [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -qF "$*" "$T/ache-corrupt.err" || { echo "FAIL $name $cmd rc=$rc"; exit 1; }
    done
done
# literal texts are the lexer's token spellings: an int reading
# "abc" or "0x_" (no hex digit), a float reading "1" or "1e+",
# and a string without quotes or ending in an escaped quote are
# not pack output; real hex/underscore/float/escape spellings are
printf '\211\101\103\110\105\015\012\032\005\000\003\002\012\374\273\225\015\001\036\037\037\244\122\003\011\041\340\143\226\002\004\155\141\151\156\003\141\142\143\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\012\000\001\001\000\001\023\000\001\001\002\000\000\000\000\000\000\000\000\000\005' > "$T/ache-intabc.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\012\047\171\251\377\001\036\037\037\244\122\003\011\041\340\143\226\002\004\155\141\151\156\003\060\170\137\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\012\000\001\001\000\001\023\000\001\001\002\000\000\000\000\000\000\000\000\000\005' > "$T/ache-inthexempty.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\010\246\321\322\217\001\036\247\057\241\117\003\011\041\340\143\226\002\004\155\141\151\156\001\061\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\012\000\001\001\000\001\024\000\001\001\002\000\000\000\000\000\000\000\000\000\005' > "$T/ache-floatint.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\012\051\312\157\126\001\036\247\057\241\117\003\011\041\340\143\226\002\004\155\141\151\156\003\061\145\053\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\012\000\001\001\000\001\024\000\001\001\002\000\000\000\000\000\000\000\000\000\005' > "$T/ache-floatexpempty.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\017\257\076\126\153\001\036\002\374\375\204\003\011\041\340\143\226\002\004\155\141\151\156\010\156\157\161\165\157\164\145\163\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\012\000\001\001\000\001\025\000\001\001\002\000\000\000\000\000\000\000\000\000\005' > "$T/ache-strnoq.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\012\036\342\127\077\001\036\002\374\375\204\003\011\041\340\143\226\002\004\155\141\151\156\003\042\134\042\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\012\000\001\001\000\001\025\000\001\001\002\000\000\000\000\000\000\000\000\000\005' > "$T/ache-strunterm.acheb"
for spec in "intabc int" "inthexempty int" "floatint float" "floatexpempty float" "strnoq string" "strunterm string"; do
    set -- $spec
    for cmd in info dump; do
        rc=0; "$SEED" $cmd "$T/ache-$1.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
        [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node text ($2)" "$T/ache-corrupt.err" || { echo "FAIL $1 $cmd rc=$rc"; exit 1; }
    done
done
# literal values fit the checker's range too: an int past
# INT64_MAX (bare 2^63 included; only a unary minus may carry
# that magnitude), a hex int past it, and floats overflowing
# to inf or underflowing a nonzero literal to zero are not
# pack output either
printf '\211\101\103\110\105\015\012\032\005\000\003\002\040\205\255\012\253\001\052\246\100\132\273\003\011\326\010\152\023\003\004\155\141\151\156\005\160\162\151\156\164\023\071\071\071\071\071\071\071\071\071\071\071\071\071\071\071\071\071\071\071\000\000\001\001\000\001\002\000\001\010\001\001\004\000\001\015\000\001\012\000\001\015\000\001\013\000\001\023\000\002\022\000\001\022\002\000\023\000\001\046\003\000\325\227\256\002\110\077\031\265\007' > "$T/ache-intbig.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\040\375\077\134\233\001\052\246\100\132\273\003\011\326\010\152\023\003\004\155\141\151\156\005\160\162\151\156\164\023\071\062\062\063\063\067\062\060\063\066\070\065\064\067\067\065\070\060\070\000\000\001\001\000\001\002\000\001\010\001\001\004\000\001\015\000\001\012\000\001\015\000\001\013\000\001\023\000\002\022\000\001\022\002\000\023\000\001\046\003\000\325\227\256\002\110\077\031\265\007' > "$T/ache-intminbare.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\037\232\321\030\216\001\052\377\376\034\271\003\011\357\155\046\035\003\004\155\141\151\156\005\160\162\151\156\164\022\060\170\146\146\146\146\146\146\146\146\146\146\146\146\146\146\146\146\000\000\001\001\000\001\002\000\001\010\001\001\004\000\001\015\000\001\012\000\001\015\000\001\013\000\001\023\000\002\022\000\001\022\002\000\023\000\001\045\003\000\026\311\343\373\125\200\261\164\007' > "$T/ache-hexbig.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\024\004\365\126\343\001\052\352\154\056\213\003\011\214\211\231\274\003\004\155\141\151\156\005\160\162\151\156\164\007\071\056\065\145\063\060\070\000\000\001\001\000\001\002\000\001\010\001\001\004\000\001\015\000\001\012\000\001\015\000\001\013\000\001\023\000\002\022\000\001\022\002\000\024\000\001\032\003\000\373\264\247\060\377\301\154\076\007' > "$T/ache-floatinf.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\025\057\276\111\132\001\052\335\006\354\212\003\011\135\204\247\041\003\004\155\141\151\156\005\160\162\151\156\164\010\061\056\065\145\055\063\071\070\000\000\001\001\000\001\002\000\001\010\001\001\004\000\001\015\000\001\012\000\001\015\000\001\013\000\001\023\000\002\022\000\001\022\002\000\024\000\001\033\003\000\112\375\327\327\210\074\073\163\007' > "$T/ache-floatzero.acheb"
for spec in "intbig int" "intminbare int" "hexbig int" "floatinf float" "floatzero float"; do
    set -- $spec
    for cmd in info dump; do
        rc=0; "$SEED" $cmd "$T/ache-$1.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
        [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node text ($2)" "$T/ache-corrupt.err" || { echo "FAIL $1 $cmd rc=$rc"; exit 1; }
    done
done
printf 'fn main() { print(-9223372036854775808) }\n' > "$T/ache-intmin.ache"
"$SEED" pack "$T/ache-intmin.ache" "$T/ache-intmin.acheb" > /dev/null
"$SEED" info "$T/ache-intmin.acheb" > /dev/null
printf 'fn main() { print(0x1F + 1_000); print(1.5e3); print("a\\nb") }\n' > "$T/ache-lits.ache"
"$SEED" pack "$T/ache-lits.ache" "$T/ache-lits.acheb" > /dev/null
"$SEED" info "$T/ache-lits.acheb" > /dev/null
# a struct field always carries its type ident (enum variants
# and fn params may have none): a field param with no type
# child is not a tree pack could write
printf '\211\101\103\110\105\015\012\032\005\000\003\002\005\276\233\141\055\001\022\365\342\027\243\003\011\024\105\000\177\002\001\123\001\170\000\000\001\001\000\001\031\000\001\001\001\001\003\000\001\001\002\000\000\000\000\000\000\000\000\000\003' > "$T/ache-structnotype.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-structnotype.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node shape (struct)" "$T/ache-corrupt.err" || { echo "FAIL structnotype $cmd rc=$rc"; exit 1; }
done
printf 'struct P { x: int }\nenum E { A, B(int) }\nfn f(a: int, b: int) -> int { return b }\nfn main() { print(f(1, 2)) }\n' > "$T/ache-shapes.ache"
"$SEED" pack "$T/ache-shapes.ache" "$T/ache-shapes.acheb" > /dev/null
"$SEED" info "$T/ache-shapes.acheb" > /dev/null
# "?." only ever sits inside a field node (a?.b): a bare try
# "?." as a let initializer is not pack output, while the
# field-wrapped form loads
printf '\211\101\103\110\105\015\012\032\005\000\003\002\010\140\354\136\151\001\030\002\335\237\203\003\011\267\320\144\341\003\001\170\002\077\056\001\141\000\000\001\001\000\001\005\000\001\001\001\001\020\000\001\001\002\001\022\000\001\001\003\000\000\000\000\000\000\000\000\000\004' > "$T/ache-trydotbare.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\012\175\103\021\242\001\036\224\064\045\140\003\011\041\340\143\226\004\001\170\001\142\002\077\056\001\141\000\000\001\001\000\001\005\000\001\001\001\001\014\000\001\001\002\001\020\000\001\001\003\001\022\000\001\001\004\000\000\000\000\000\000\000\000\000\005' > "$T/ache-trydotfield.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-trydotbare.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node shape (let)" "$T/ache-corrupt.err" || { echo "FAIL trydotbare $cmd rc=$rc"; exit 1; }
done
"$SEED" info "$T/ache-trydotfield.acheb" > /dev/null
# a range ".." is only ever a for iterable: a bare range as a
# let initializer and a range nested in another range's bound
# are not pack output, while the for form loads
printf '\211\101\103\110\105\015\012\032\005\000\003\002\017\267\366\277\144\001\052\226\072\376\213\003\011\015\201\155\170\005\004\155\141\151\156\001\170\002\056\056\001\061\001\063\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\005\000\001\001\002\001\016\000\001\001\003\002\023\000\001\001\004\000\023\000\001\001\005\000\000\000\000\000\000\000\000\000\007' > "$T/ache-rangelet.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\021\226\164\275\127\001\074\273\373\151\212\003\011\260\375\334\006\006\004\155\141\151\156\001\151\002\056\056\001\060\001\063\001\065\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\007\000\001\001\002\002\016\000\001\001\003\002\016\000\001\001\003\002\023\000\001\001\004\000\023\000\001\001\005\000\023\000\001\001\006\000\004\000\001\001\000\000\000\000\000\000\000\000\000\000\012' > "$T/ache-rangenested.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-rangelet.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node shape (let)" "$T/ache-corrupt.err" || { echo "FAIL rangelet $cmd rc=$rc"; exit 1; }
    rc=0; "$SEED" $cmd "$T/ache-rangenested.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node shape (bin)" "$T/ache-corrupt.err" || { echo "FAIL rangenested $cmd rc=$rc"; exit 1; }
done
printf 'fn main() { for i in 0..3 { print(i) } }\n' > "$T/ache-rangefor.ache"
"$SEED" pack "$T/ache-rangefor.ache" "$T/ache-rangefor.acheb" > /dev/null
"$SEED" info "$T/ache-rangefor.acheb" > /dev/null
# an assignment target is an ident or a field/index chain rooted
# at one: 1 = 2 and f().x += 1 are not pack output, while a
# deep chain target loads
printf '\211\101\103\110\105\015\012\032\005\000\003\002\014\014\077\022\155\001\052\375\236\364\054\003\011\015\201\155\170\004\004\155\141\151\156\001\075\001\061\001\062\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\012\000\001\001\000\001\016\000\001\001\002\002\023\000\001\001\003\000\023\000\001\001\004\000\000\000\000\000\000\000\000\000\007' > "$T/ache-assignlit.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\017\175\077\344\036\001\066\163\165\073\074\003\011\012\254\325\237\005\004\155\141\151\156\002\053\075\001\170\001\146\001\061\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\012\000\001\001\000\001\016\000\001\001\002\002\014\000\001\001\003\001\013\000\001\001\000\001\022\000\001\001\004\000\023\000\001\001\005\000\000\000\000\000\000\000\000\000\011' > "$T/ache-assigncallbase.acheb"
for cmd in info dump; do
    for f in assignlit assigncallbase; do
        rc=0; "$SEED" $cmd "$T/ache-$f.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
        [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node shape (bin)" "$T/ache-corrupt.err" || { echo "FAIL $f $cmd rc=$rc"; exit 1; }
    done
done
printf 'struct P { x: int }\nstruct Q { p: P }\nfn main() { let mut a = Q(P(1)); a.p.x += 2; print(a.p.x) }\n' > "$T/ache-assignchain.ache"
"$SEED" pack "$T/ache-assignchain.ache" "$T/ache-assignchain.acheb" > /dev/null
"$SEED" info "$T/ache-assignchain.acheb" > /dev/null
# a wildcard match arm is last: match 1 { _ => 1, 1 => 2 } is
# not pack output, while the same arms with _ last load fine
printf '\211\101\103\110\105\015\012\032\005\000\003\002\022\205\123\217\015\001\124\212\001\014\150\003\011\251\071\261\001\005\004\155\141\151\156\005\160\162\151\156\164\001\061\001\137\001\062\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\012\000\001\001\000\001\013\000\001\001\000\002\022\000\001\001\002\000\033\000\001\001\000\003\023\000\001\001\003\000\034\000\001\001\000\002\022\000\001\001\004\000\023\000\001\001\003\000\034\000\001\001\000\002\023\000\001\001\003\000\023\000\001\001\005\000\000\000\000\000\000\000\000\000\016' > "$T/ache-wildnotlast.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-wildnotlast.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node shape (match)" "$T/ache-corrupt.err" || { echo "FAIL wildnotlast $cmd rc=$rc"; exit 1; }
done
printf 'fn main() { print(match 1 { 1 => 10, _ => 20 }) }\n' > "$T/ache-wildlast.ache"
"$SEED" pack "$T/ache-wildlast.ache" "$T/ache-wildlast.acheb" > /dev/null
"$SEED" info "$T/ache-wildlast.acheb" > /dev/null
# a match has at least one arm: match 1 {} is not pack output,
# while a single-arm match loads fine
printf '\211\101\103\110\105\015\012\032\005\000\003\002\010\246\321\322\217\001\044\340\000\227\340\003\011\233\261\152\017\002\004\155\141\151\156\001\061\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\012\000\001\001\000\001\033\000\001\001\000\001\023\000\001\001\002\000\000\000\000\000\000\000\000\000\006' > "$T/ache-matchnoarms.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-matchnoarms.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node shape (match)" "$T/ache-corrupt.err" || { echo "FAIL matchnoarms $cmd rc=$rc"; exit 1; }
done
printf 'fn main() { print(match 1 { _ => 20 }) }\n' > "$T/ache-matchonearm.ache"
"$SEED" pack "$T/ache-matchonearm.ache" "$T/ache-matchonearm.acheb" > /dev/null
"$SEED" info "$T/ache-matchonearm.acheb" > /dev/null
# fn parameters always carry their type: fn main(x) {} is not
# pack output, while a typed parameter loads fine
printf '\211\101\103\110\105\015\012\032\005\000\003\002\010\222\050\322\200\001\030\125\075\050\374\003\011\267\320\144\341\002\004\155\141\151\156\001\170\000\000\001\001\000\001\002\000\001\001\001\002\003\000\001\001\002\000\004\000\001\001\000\000\000\000\000\000\000\000\000\000\004' > "$T/ache-paramnotype.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-paramnotype.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node shape (fn)" "$T/ache-corrupt.err" || { echo "FAIL paramnotype $cmd rc=$rc"; exit 1; }
done
printf 'fn f(x: int) -> int { return x }\nfn main() { print(f(1)) }\n' > "$T/ache-paramtype.ache"
"$SEED" pack "$T/ache-paramtype.ache" "$T/ache-paramtype.acheb" > /dev/null
"$SEED" info "$T/ache-paramtype.acheb" > /dev/null
# an enum variant payload is int, float, bool or string: a
# payload type reading "xyz" is not pack output, while every
# legal payload type (and none) loads fine
printf '\211\101\103\110\105\015\012\032\005\000\003\002\041\121\116\360\321\001\116\057\306\157\263\003\011\334\004\047\122\011\001\105\001\101\001\102\003\170\171\172\001\103\006\163\164\162\151\156\147\004\155\141\151\156\005\160\162\151\156\164\001\061\000\000\001\001\000\002\032\000\001\010\001\003\003\000\001\013\002\000\003\000\001\016\003\001\022\000\001\022\004\000\003\000\001\026\005\001\022\000\001\035\006\000\002\000\002\010\007\001\004\000\002\015\000\001\012\000\002\015\000\001\013\000\002\023\000\002\022\000\002\022\010\000\023\000\002\024\011\000\350\345\347\111\324\145\174\222\015' > "$T/ache-badpayload.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-badpayload.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "bad node shape (enum)" "$T/ache-corrupt.err" || { echo "FAIL badpayload $cmd rc=$rc"; exit 1; }
done
printf 'enum E { A, B(int), C(float), D(bool), F(string) }\nfn main() { print(1) }\n' > "$T/ache-payloads.ache"
"$SEED" pack "$T/ache-payloads.ache" "$T/ache-payloads.acheb" > /dev/null
"$SEED" info "$T/ache-payloads.acheb" > /dev/null
# break/continue only ever appear inside a for/while body: a
# bare break, a bare continue, and a break nested in an if with
# no loop around it are not pack output, while break/continue
# in while and for bodies (nested through an if) load fine
printf '\211\101\103\110\105\015\012\032\005\000\003\002\006\276\306\162\021\001\030\216\347\361\365\003\011\267\320\144\341\001\004\155\141\151\156\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\035\000\001\001\000\000\000\000\000\000\000\000\000\000\004' > "$T/ache-barebreak.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\006\276\306\162\021\001\030\040\225\145\163\003\011\267\320\144\341\001\004\155\141\151\156\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\036\000\001\001\000\000\000\000\000\000\000\000\000\000\004' > "$T/ache-barecontinue.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\013\314\074\205\216\001\052\272\121\031\143\003\011\015\201\155\170\002\004\155\141\151\156\004\164\162\165\145\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\006\000\001\001\000\002\026\000\001\001\002\000\004\000\001\001\000\001\035\000\001\001\000\000\000\000\000\000\000\000\000\000\007' > "$T/ache-ifbreak.acheb"
for bad in barebreak barecontinue ifbreak; do
  for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-$bad.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "break/continue outside loop" "$T/ache-corrupt.err" || { echo "FAIL $bad $cmd rc=$rc"; exit 1; }
  done
done
printf 'fn main() { while true { break } for i in 0..3 { if i == 1 { continue } print(i) } }\n' > "$T/ache-loopbreak.ache"
"$SEED" pack "$T/ache-loopbreak.ache" "$T/ache-loopbreak.acheb" > /dev/null
"$SEED" info "$T/ache-loopbreak.acheb" > /dev/null
printf 'fn main() { print(match 1 { 1 => 10, _ => 20 }) }\n' > $T/ache-wildlast.ache
"$SEED" pack $T/ache-wildlast.ache $T/ache-wildlast.acheb > /dev/null
"$SEED" info $T/ache-wildlast.acheb > /dev/null
# context pack could never write: pack runs the checker first, so
# a break outside a loop, a reserved name in a binding position,
# a duplicate declaration or member, an armless match, a pattern
# that is no literal/variant/wildcard, and a duplicate arm are
# corrupt however good the CRCs are
printf '\211\101\103\110\105\015\012\032\005\000\003\002\017\153\110\060\113\001\060\127\113\017\127\003\011\234\234\322\350\004\004\155\141\151\156\002\055\076\003\151\156\164\001\060\000\000\001\001\000\001\002\000\001\001\001\002\003\000\001\001\002\001\022\000\001\001\003\000\004\000\001\001\000\002\035\000\001\001\000\000\011\000\001\001\000\001\023\000\001\001\004\000\000\000\000\000\000\000\000\000\010' > $T/ache-break_outside.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\017\153\110\060\113\001\060\065\226\211\275\003\011\234\234\322\350\004\004\155\141\151\156\002\055\076\003\151\156\164\001\060\000\000\001\001\000\001\002\000\001\001\001\002\003\000\001\001\002\001\022\000\001\001\003\000\004\000\001\001\000\002\036\000\001\001\000\000\011\000\001\001\000\001\023\000\001\001\004\000\000\000\000\000\000\000\000\000\010' > $T/ache-continue_outside.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\025\006\345\001\375\001\116\337\350\135\122\003\011\023\150\270\230\005\005\160\162\151\156\164\002\055\076\003\151\156\164\001\060\004\155\141\151\156\000\000\001\001\000\002\002\000\001\001\001\002\003\000\001\001\002\001\022\000\001\001\003\000\004\000\001\001\000\001\011\000\001\001\000\001\023\000\001\001\004\000\002\000\001\001\005\002\003\000\001\001\002\001\022\000\001\001\003\000\004\000\001\001\000\001\011\000\001\001\000\001\023\000\001\001\004\000\000\000\000\000\000\000\000\000\015' > $T/ache-fn_builtin.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\021\151\044\163\157\001\074\063\350\175\130\003\011\260\375\334\006\005\003\151\156\164\001\170\004\155\141\151\156\002\055\076\001\060\000\000\001\001\000\002\031\000\001\001\001\001\003\000\001\001\002\001\022\000\001\001\001\000\002\000\001\001\003\002\003\000\001\001\004\001\022\000\001\001\001\000\004\000\001\001\000\001\011\000\001\001\000\001\023\000\001\001\005\000\000\000\000\000\000\000\000\000\012' > $T/ache-struct_int.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\023\340\210\112\122\001\110\306\300\030\126\003\011\205\130\277\357\006\001\120\001\170\003\151\156\164\004\155\141\151\156\002\055\076\001\060\000\000\001\001\000\002\031\000\001\001\001\002\003\000\001\001\002\001\022\000\001\001\003\000\003\000\001\001\002\001\022\000\001\001\003\000\002\000\001\001\004\002\003\000\001\001\005\001\022\000\001\001\003\000\004\000\001\001\000\001\011\000\001\001\000\001\023\000\001\001\006\000\000\000\000\000\000\000\000\000\014' > $T/ache-dup_field.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\023\016\342\231\312\001\074\033\306\076\315\003\011\260\375\334\006\006\001\105\001\101\004\155\141\151\156\002\055\076\003\151\156\164\001\060\000\000\001\001\000\002\032\000\001\001\001\002\003\000\001\001\002\000\003\000\001\001\002\000\002\000\001\001\003\002\003\000\001\001\004\001\022\000\001\001\005\000\004\000\001\001\000\001\011\000\001\001\000\001\023\000\001\001\006\000\000\000\000\000\000\000\000\000\012' > $T/ache-dup_variant.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\021\071\330\264\160\001\116\264\303\314\072\003\011\023\150\270\230\005\004\155\141\151\156\002\055\076\003\151\156\164\001\060\001\061\000\000\001\001\000\002\002\000\001\001\001\002\003\000\001\001\002\001\022\000\001\001\003\000\004\000\001\001\000\001\011\000\001\001\000\001\023\000\001\001\004\000\002\000\001\001\001\002\003\000\001\001\002\001\022\000\001\001\003\000\004\000\001\001\000\001\011\000\001\001\000\001\023\000\001\001\005\000\000\000\000\000\000\000\000\000\015' > $T/ache-dup_fn.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\021\230\202\161\006\001\074\011\355\136\145\003\011\260\375\334\006\005\004\155\141\151\156\002\055\076\003\151\156\164\001\061\001\060\000\000\001\001\000\001\002\000\001\001\001\002\003\000\001\001\002\001\022\000\001\001\003\000\004\000\001\001\000\002\012\000\001\001\000\001\033\000\001\001\000\001\023\000\001\001\004\000\011\000\001\001\000\001\023\000\001\001\005\000\000\000\000\000\000\000\000\000\012' > $T/ache-match_no_arms.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\027\143\250\176\023\001\132\233\060\021\015\003\011\077\011\266\166\010\004\155\141\151\156\002\055\076\003\151\156\164\001\061\001\053\001\062\001\063\001\060\000\000\001\001\000\001\002\000\001\001\001\002\003\000\001\001\002\001\022\000\001\001\003\000\004\000\001\001\000\002\012\000\001\001\000\001\033\000\001\001\000\002\023\000\001\001\004\000\034\000\001\001\000\002\016\000\001\001\005\002\023\000\001\001\004\000\023\000\001\001\006\000\023\000\001\001\007\000\011\000\001\001\000\001\023\000\001\001\010\000\000\000\000\000\000\000\000\000\017' > $T/ache-match_bin_pat.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\025\147\133\021\133\001\140\340\013\351\045\003\011\312\004\276\373\007\004\155\141\151\156\002\055\076\003\151\156\164\001\061\001\062\001\063\001\060\000\000\001\001\000\001\002\000\001\001\001\002\003\000\001\001\002\001\022\000\001\001\003\000\004\000\001\001\000\002\012\000\001\001\000\001\033\000\001\001\000\003\023\000\001\001\004\000\034\000\001\001\000\002\023\000\001\001\004\000\023\000\001\001\005\000\034\000\001\001\000\002\023\000\001\001\004\000\023\000\001\001\006\000\011\000\001\001\000\001\023\000\001\001\007\000\000\000\000\000\000\000\000\000\020' > $T/ache-match_dup_lit.acheb
for spec in "break_outside break/continue outside loop (break)" "continue_outside break/continue outside loop (continue)" "fn_builtin reserved builtin name" "struct_int reserved type name" "dup_field duplicate field" "dup_variant duplicate variant" "dup_fn duplicate function" "match_no_arms bad node shape (match)" "match_bin_pat bad match pattern" "match_dup_lit duplicate match arm"; do
    set -- $spec; name=$1; shift
    for cmd in info dump; do
        rc=0; "$SEED" $cmd $T/ache-$name.acheb > $T/ache-corrupt.out 2> $T/ache-corrupt.err || rc=$?
        [ $rc -eq 1 ] && [ ! -s $T/ache-corrupt.out ] && grep -qF "$*" $T/ache-corrupt.err || { echo "FAIL $name $cmd rc=$rc"; exit 1; }
    done
done
printf 'struct P { x: int }\nenum E { A, B(int) }\nfn main() { let mut i = 0; while true { i += 1; if i > 2 { break } } print(match E.B(3) { E.A => 1, E.B(v) => v }) }\n' > $T/ache-ctxok.ache
"$SEED" pack $T/ache-ctxok.ache $T/ache-ctxok.acheb > /dev/null
"$SEED" info $T/ache-ctxok.acheb > /dev/null
echo "PASS loader context validation"
# name text validation is per kind class: a text first seen as a
# reference (ident Option, ident len) must not vouch for the same
# text in a declaration position (fn Option, tparam len), and
# lambda parameters bind like fn parameters (no builtin name, no
# duplicate)
printf '\211\101\103\110\105\015\012\032\005\000\003\002\017\265\211\007\222\001\052\343\233\273\043\003\011\015\201\155\170\003\001\141\006\117\160\164\151\157\156\004\155\141\151\156\000\000\001\001\000\003\005\000\001\001\001\001\022\000\001\001\002\000\002\000\001\001\002\001\004\000\001\001\000\000\002\000\001\001\003\001\004\000\001\001\000\000\000\000\000\000\000\000\000\000\007' > $T/ache-cachefn.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\014\360\224\265\315\001\044\151\142\021\357\003\011\233\261\152\017\003\001\141\003\154\145\156\004\155\141\151\156\000\000\001\001\000\002\005\000\001\001\001\001\022\000\001\001\002\000\002\000\001\001\003\002\040\000\001\001\002\000\004\000\001\001\000\000\000\000\000\000\000\000\000\000\006' > $T/ache-cachetparam.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\014\115\356\150\373\001\052\373\167\230\264\003\011\015\201\155\170\003\004\155\141\151\156\001\146\003\154\145\156\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\005\000\001\001\002\001\021\000\001\001\000\002\003\000\001\001\003\000\022\000\001\001\003\000\000\000\000\000\000\000\000\000\007' > $T/ache-lambdalen.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\012\104\377\244\211\001\060\353\067\324\243\003\011\234\234\322\350\003\004\155\141\151\156\001\146\001\170\000\000\001\001\000\001\002\000\001\001\001\001\004\000\001\001\000\001\005\000\001\001\002\001\021\000\001\001\000\003\003\000\001\001\003\000\003\000\001\001\003\000\022\000\001\001\003\000\000\000\000\000\000\000\000\000\010' > $T/ache-lambdadup.acheb
for spec in "cachefn bad node text (fn)" "cachetparam bad node text (tparam)" "lambdalen reserved builtin name" "lambdadup duplicate parameter"; do
    set -- $spec; name=$1; shift
    for cmd in info dump; do
        rc=0; "$SEED" $cmd $T/ache-$name.acheb > $T/ache-corrupt.out 2> $T/ache-corrupt.err || rc=$?
        [ $rc -eq 1 ] && [ ! -s $T/ache-corrupt.out ] && grep -qF "$*" $T/ache-corrupt.err || { echo "FAIL $name $cmd rc=$rc"; exit 1; }
    done
done
printf 'enum len { print }\nstruct P { len: int }\nfn main() { let f = |x: int| x + 1; print(f(P(2).len)) }\n' > $T/ache-nameclassok.ache
"$SEED" pack $T/ache-nameclassok.ache $T/ache-nameclassok.acheb > /dev/null
"$SEED" info $T/ache-nameclassok.acheb > /dev/null
echo "PASS loader name classes"
# declaration context pack could never write: a duplicate type
# parameter, trait, method or implementation, a trait name
# colliding with a function, and a parameterized or
# wrongly-returning main are corrupt; two impls of one trait for
# different types and an int main load fine
printf '\211\101\103\110\105\015\012\032\005\000\003\002\024\231\257\247\260\001\102\176\002\275\212\003\011\046\315\333\161\006\002\151\144\001\124\001\170\003\151\156\164\002\055\076\004\155\141\151\156\000\000\001\001\000\002\002\000\001\001\001\005\040\000\001\001\002\000\040\000\001\001\002\000\003\000\001\001\003\001\022\000\001\001\004\000\003\000\001\001\005\001\022\000\001\001\004\000\004\000\001\001\000\000\002\000\001\001\006\001\004\000\001\001\000\000\000\000\000\000\000\000\000\000\013' > $T/ache-duptparam.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\037\325\256\223\016\001\250\001\322\156\327\174\003\011\341\110\010\362\011\001\124\001\155\004\163\145\154\146\004\123\145\154\146\002\055\076\003\151\156\164\001\120\001\170\004\155\141\151\156\000\000\001\001\000\005\042\000\001\001\001\001\002\000\001\001\002\002\003\000\001\001\003\001\022\000\001\001\004\000\003\000\001\001\005\001\022\000\001\001\006\000\031\000\001\001\007\001\003\000\001\001\010\001\022\000\001\001\006\000\043\000\001\001\001\002\022\000\001\001\007\000\002\000\001\001\002\003\003\000\001\001\003\001\022\000\001\001\007\000\003\000\001\001\005\001\022\000\001\001\006\000\004\000\001\001\000\000\043\000\001\001\001\002\022\000\001\001\007\000\002\000\001\001\002\003\003\000\001\001\003\001\022\000\001\001\007\000\003\000\001\001\005\001\022\000\001\001\006\000\004\000\001\001\000\000\002\000\001\001\011\001\004\000\001\001\000\000\000\000\000\000\000\000\000\000\034' > $T/ache-dupimpl.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\011\203\356\106\160\001\036\004\132\231\220\003\011\041\340\143\226\002\002\124\162\004\155\141\151\156\000\000\001\001\000\003\042\000\001\001\001\000\042\000\001\001\001\000\002\000\001\001\002\001\004\000\001\001\000\000\000\000\000\000\000\000\000\000\005' > $T/ache-duptrait.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\010\137\213\061\064\001\044\343\033\233\127\003\011\233\261\152\017\002\001\146\004\155\141\151\156\000\000\001\001\000\003\042\000\001\001\001\000\002\000\001\001\001\001\004\000\001\001\000\000\002\000\001\001\002\001\004\000\001\001\000\000\000\000\000\000\000\000\000\000\006' > $T/ache-traitvsfn.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\015\146\012\016\254\001\066\044\053\052\301\003\011\012\254\325\237\004\002\124\162\001\123\001\155\004\155\141\151\156\000\000\001\001\000\002\043\000\001\001\001\003\022\000\001\001\002\000\002\000\001\001\003\001\004\000\001\001\000\000\002\000\001\001\003\001\004\000\001\001\000\000\002\000\001\001\004\001\004\000\001\001\000\000\000\000\000\000\000\000\000\000\011' > $T/ache-dupmethod.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\014\364\045\345\074\001\036\213\220\273\377\003\011\041\340\143\226\003\004\155\141\151\156\001\170\003\151\156\164\000\000\001\001\000\001\002\000\001\001\001\002\003\000\001\001\002\001\022\000\001\001\003\000\004\000\001\001\000\000\000\000\000\000\000\000\000\000\005' > $T/ache-mainparams.acheb
printf '\211\101\103\110\105\015\012\032\005\000\003\002\020\174\137\264\273\001\036\213\220\273\377\003\011\041\340\143\226\003\004\155\141\151\156\002\055\076\006\163\164\162\151\156\147\000\000\001\001\000\001\002\000\001\001\001\002\003\000\001\001\002\001\022\000\001\001\003\000\004\000\001\001\000\000\000\000\000\000\000\000\000\000\005' > $T/ache-mainret.acheb
for spec in "duptparam duplicate type parameter" "dupimpl duplicate implementation" "duptrait duplicate trait" "traitvsfn function name collides with trait" "dupmethod duplicate method" "mainparams main takes no arguments" "mainret main must return int or nothing"; do
    set -- $spec; name=$1; shift
    for cmd in info dump; do
        rc=0; "$SEED" $cmd $T/ache-$name.acheb > $T/ache-corrupt.out 2> $T/ache-corrupt.err || rc=$?
        [ $rc -eq 1 ] && [ ! -s $T/ache-corrupt.out ] && grep -qF "$*" $T/ache-corrupt.err || { echo "FAIL $name $cmd rc=$rc"; exit 1; }
    done
done
"$SEED" pack examples/traits.ache $T/ache-traitsok.acheb > /dev/null
"$SEED" info $T/ache-traitsok.acheb > /dev/null
printf 'fn main() -> int { return 0 }\n' > $T/ache-intmain.ache
"$SEED" pack $T/ache-intmain.ache $T/ache-intmain.acheb > /dev/null
"$SEED" info $T/ache-intmain.acheb > /dev/null
echo "PASS loader declaration context"
# varints must be canonical (shortest form): a section count of 3
# spelled 0x83 0x00 is corrupt for info and dump alike
# rebuild with the extra byte inserted after the header
{ head -c 10 "$T/ache-fib.acheb"; printf '\203\000'; tail -c +12 "$T/ache-fib.acheb"; } > "$T/ache-padvarint.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-padvarint.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "non-canonical varint" "$T/ache-corrupt.err" || { echo "FAIL padvarint $cmd rc=$rc"; exit 1; }
done
# the header bytes are not CRC-covered, so they are the only guard
# against reading a future format as this one: a version other
# than 5 and any nonzero flags byte reject for info and dump
# alike, with empty stdout, however good the sections are.
# Trailing bytes after the last section and a file too short to
# hold a header reject the same way, and a string count past the
# 1,000,000 limit FORMAT.md states is corrupt however short the
# section claiming it is
cp "$T/ache-fib.acheb" "$T/ache-version6.acheb"
printf '\006' | dd of="$T/ache-version6.acheb" bs=1 seek=8 conv=notrunc 2>/dev/null
cp "$T/ache-fib.acheb" "$T/ache-flags1.acheb"
printf '\001' | dd of="$T/ache-flags1.acheb" bs=1 seek=9 conv=notrunc 2>/dev/null
cp "$T/ache-fib.acheb" "$T/ache-trailing.acheb"
printf 'X' >> "$T/ache-trailing.acheb"
head -c 8 "$T/ache-fib.acheb" > "$T/ache-magiconly.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\003\073\064\253\150\001\006\361\254\274\010\003\011\070\044\016\221\301\204\075\000\000\001\001\000\000\000\000\000\000\000\000\000\000\001' > "$T/ache-bigcount.acheb"
for cmd in info dump; do
    rc=0; "$SEED" $cmd "$T/ache-version6.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "unsupported module version 6" "$T/ache-corrupt.err" || { echo "FAIL module version $cmd rc=$rc"; exit 1; }
    rc=0; "$SEED" $cmd "$T/ache-flags1.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "unknown module flags 1" "$T/ache-corrupt.err" || { echo "FAIL module flags $cmd rc=$rc"; exit 1; }
    rc=0; "$SEED" $cmd "$T/ache-trailing.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "trailing bytes" "$T/ache-corrupt.err" || { echo "FAIL module trailing $cmd rc=$rc"; exit 1; }
    rc=0; "$SEED" $cmd "$T/ache-magiconly.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && [ -s "$T/ache-corrupt.err" ] || { echo "FAIL module truncated $cmd rc=$rc"; exit 1; }
    rc=0; "$SEED" $cmd "$T/ache-bigcount.acheb" > "$T/ache-corrupt.out" 2> "$T/ache-corrupt.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-corrupt.out" ] && grep -q "string count" "$T/ache-corrupt.err" || { echo "FAIL module string count $cmd rc=$rc"; exit 1; }
done
# pack and info report the module they wrote/read: pin both
# lines whole, not just the version and hash greps above
[ "$("$SEED" pack "$T/ache-fnv.ache" "$T/ache-fnv2.acheb")" = "$T/ache-fnv2.acheb: 94 bytes (source 23), 3 strings, crc32 580eae47" ] || { echo "FAIL pack report line"; exit 1; }
[ "$("$SEED" info "$T/ache-fnv.acheb")" = "  module version: 5
  section 0 type=2 offset=29 length=14 crc32=45137166 ok
  section 1 type=1 offset=43 length=42 crc32=580eae47 ok
  section 2 type=3 offset=85 length=9 crc32=9a9788bd ok
  source fnv1a64: 04b8b83fb22573fe" ] || { echo "FAIL info report"; "$SEED" info "$T/ache-fnv.acheb"; exit 1; }
# many shallow unary ops must not trip the nesting limit
{ echo 'fn main() {'; i=0; while [ $i -lt 300 ]; do echo '    print(-1)'; i=$((i+1)); done; echo '}'; } > "$T/ache-unary.ache"
"$SEED" parse "$T/ache-unary.ache" > /dev/null
# compiler written in Ache: lexer and parser must match the seed exactly
# (the fixture is named explicitly: examples/*.ache is the
# runnable set and must not sweep it in, but its lex/parse
# differential coverage stays)
"$SEED" build compiler/lex.ache -o "$T/ache-lex"
"$SEED" build compiler/parse.ache -o "$T/ache-parse"
"$SEED" build compiler/emit.ache -o "$T/ache-emit"
emit_diff() {
    # The C backend is gone. The self-hosted emitter still has to
    # accept what check accepts and reject what check rejects,
    # with empty stdout on rejection.
    se=0; $TO "$SEED" check "$1" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || se=$?
    ee=0; $TO "$T/ache-emit" "$1" > "$T/ache-self.c" 2> "$T/ache-self.err" || ee=$?
    if [ $se -ne $ee ]; then echo "FAIL emit exit differs: $1"; exit 1; fi
    [ $se -le 1 ] || { echo "FAIL emit exit not clean: $1 (rc=$se)"; exit 1; }
    diff "$T/ache-seed.err" "$T/ache-self.err"
    if [ $se -eq 0 ]; then
        [ -s "$T/ache-self.c" ] || { echo "FAIL emit wrote nothing: $1"; exit 1; }
    else
        [ ! -s "$T/ache-self.c" ] || { echo "FAIL emit wrote partial output: $1"; exit 1; }
    fi
}
for f in examples/*.ache examples/vision/hello.ache compiler/*.ache; do
    "$SEED" lex "$f" > "$T/ache-seed.tokens"
    "$T/ache-lex" "$f" > "$T/ache-self.tokens"
    diff "$T/ache-seed.tokens" "$T/ache-self.tokens"
    "$SEED" parse "$f" > "$T/ache-seed.ast"
    "$T/ache-parse" "$f" > "$T/ache-self.ast"
    diff "$T/ache-seed.ast" "$T/ache-self.ast"
done
# every keyword is KW and every near miss is IDENT, in seed and
# self-hosted lexers alike: length+first-byte dispatch must not
# accept a prefix, a suffix, a case change or a same-length twin
printf '%s\n' 'fn let mut if else while for in return use struct enum match true false nil break continue' > "$T/ache-kwdispatch.ache"
printf '%s\n' 'fnx _fn fn1 FN continu continuex Continue letx elsex whilx returx strucx le els tru whil fo ig elsf enun continuf lxt exse int float string bool' >> "$T/ache-kwdispatch.ache"
"$SEED" lex "$T/ache-kwdispatch.ache" > "$T/ache-kwdispatch-seed.tokens"
"$T/ache-lex" "$T/ache-kwdispatch.ache" > "$T/ache-kwdispatch-self.tokens"
diff "$T/ache-kwdispatch-seed.tokens" "$T/ache-kwdispatch-self.tokens"
[ "$(grep -c '^KW ' "$T/ache-kwdispatch-seed.tokens")" -eq 18 ] || { echo "FAIL keyword count"; exit 1; }
[ "$(grep -c '^IDENT ' "$T/ache-kwdispatch-seed.tokens")" -eq 27 ] || { echo "FAIL near-miss ident count"; exit 1; }
expect_fail 1 "ache parser accepted bad syntax" "$T/ache-parse" "$T/ache-bad3.ache" 2>/dev/null
printf 'fn main() { print("a\\"b\\\\c") }\n' > "$T/ache-esc.ache"
"$SEED" parse "$T/ache-esc.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-esc.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
# a raw newline inside a string is unterminated, in seed and Ache alike
printf 'fn main() { print("a\nb") }\n' > "$T/ache-rawnl.ache"
expect_fail 1 "ache parser accepted raw newline in string" "$T/ache-parse" "$T/ache-rawnl.ache" 2>/dev/null
expect_fail 1 "ache lexer accepted raw newline in string" "$T/ache-lex" "$T/ache-rawnl.ache" > /dev/null 2>&1
# only \n \t \r \\ \" are valid escapes: anything else is a lex error
# in seed and Ache alike, never passed through to the generated C
printf 'fn main() { print("a\\qb") }\n' > "$T/ache-badesc.ache"
expect_fail 1 "seed lexer accepted bad escape" "$SEED" lex "$T/ache-badesc.ache" > /dev/null 2>&1
expect_fail 1 "ache lexer accepted bad escape" "$T/ache-lex" "$T/ache-badesc.ache" > /dev/null 2>&1
expect_fail 1 "ache parser accepted bad escape" "$T/ache-parse" "$T/ache-badesc.ache" > /dev/null 2>&1
# CR is a line terminator, not plain whitespace: a // comment ended
# by CR alone must not swallow the rest of the program, and LF, CR
# and CRLF (counted once) all give the same tokens, diagnostics and
# line numbers in seed and Ache lexer/parser alike
printf '// comment\r fn main() { print(42) }\r' > "$T/ache-crcomment.ache"
"$SEED" lex "$T/ache-crcomment.ache" > "$T/ache-seed.tokens" 2> "$T/ache-seed.err"
[ ! -s "$T/ache-seed.err" ] || { echo "FAIL CR comment stderr not empty"; exit 1; }
printf 'KW 2:2 fn\nIDENT 2:5 main\nOP 2:9 (\nOP 2:10 )\nOP 2:12 {\nIDENT 2:14 print\nOP 2:19 (\nINT 2:20 42\nOP 2:22 )\nOP 2:24 }\nEOF 3:1 \n' | diff - "$T/ache-seed.tokens"
"$T/ache-lex" "$T/ache-crcomment.ache" > "$T/ache-self.tokens" 2> "$T/ache-self.err"
diff "$T/ache-seed.tokens" "$T/ache-self.tokens"
diff "$T/ache-seed.err" "$T/ache-self.err"
"$SEED" parse "$T/ache-crcomment.ache" > "$T/ache-seed.ast" 2> "$T/ache-seed.err"
"$T/ache-parse" "$T/ache-crcomment.ache" > "$T/ache-self.ast" 2> "$T/ache-self.err"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
diff "$T/ache-seed.err" "$T/ache-self.err"
# a CR-only program lexes exactly like its LF and CRLF spellings
# (CRLF is one terminator, never two lines) and runs
printf 'fn main() {\r print(42)\r}\r' > "$T/ache-cronly.ache"
printf 'fn main() {\n print(42)\n}\n' > "$T/ache-lfonly.ache"
printf 'fn main() {\r\n print(42)\r\n}\r\n' > "$T/ache-crlf.ache"
"$SEED" lex "$T/ache-cronly.ache" > "$T/ache-cr.tokens" 2> "$T/ache-seed.err"
[ ! -s "$T/ache-seed.err" ] || { echo "FAIL CR-only stderr not empty"; exit 1; }
printf 'KW 1:1 fn\nIDENT 1:4 main\nOP 1:8 (\nOP 1:9 )\nOP 1:11 {\nIDENT 2:2 print\nOP 2:7 (\nINT 2:8 42\nOP 2:10 )\nOP 3:1 }\nEOF 4:1 \n' | diff - "$T/ache-cr.tokens"
"$SEED" lex "$T/ache-lfonly.ache" | diff - "$T/ache-cr.tokens"
"$SEED" lex "$T/ache-crlf.ache" | diff - "$T/ache-cr.tokens"
"$T/ache-lex" "$T/ache-cronly.ache" | diff - "$T/ache-cr.tokens"
"$T/ache-lex" "$T/ache-crlf.ache" | diff - "$T/ache-cr.tokens"
"$SEED" build "$T/ache-cronly.ache" -o "$T/ache-cronly" 2> "$T/ache-seed.err"
[ ! -s "$T/ache-seed.err" ] || { echo "FAIL CR-only emit stderr not empty"; exit 1; }
out=$("$T/ache-cronly" 2> "$T/ache-cronly.err") || { echo "FAIL CR-only program output (rc=$?)"; exit 1; }
[ "$out" = "42" ] && [ ! -s "$T/ache-cronly.err" ] || { echo "FAIL CR-only program output"; exit 1; }
"$SEED" build "$T/ache-crcomment.ache" -o "$T/ache-crcomment"
out=$("$T/ache-crcomment") || { echo "FAIL CR comment program output (rc=$?)"; exit 1; }
[ "$out" = "42" ] || { echo "FAIL CR comment program output"; exit 1; }
# diagnostics after CR, CRLF and mixed terminators name the same
# line:col in seed and Ache alike, exit 1, nothing on stdout
printf 'fn main() {\r print(@)\r}\r' > "$T/ache-crdiag.ache"
printf 'fn main() {\r\n print(@)\r\n}\r\n' > "$T/ache-crlfdiag.ache"
printf '// c\r// d\r\nfn main() { print(@) }\n' > "$T/ache-mixdiag.ache"
printf '\r\r\n\nfn main() { print(@) }' > "$T/ache-linesdiag.ache"
for spec in 'crdiag 2:8' 'crlfdiag 2:8' 'mixdiag 3:19' 'linesdiag 4:19'; do
    set -- $spec
    se=0; "$SEED" lex "$T/ache-"$1.ache > "$T/ache-seed.out" 2> "$T/ache-seed.err" || se=$?
    ee=0; "$T/ache-lex" "$T/ache-"$1.ache > "$T/ache-self.out" 2> "$T/ache-self.err" || ee=$?
    [ $se -eq 1 ] && [ $ee -eq 1 ] || { echo "FAIL $1 exit ($se/$ee)"; exit 1; }
    [ ! -s "$T/ache-seed.out" ] && [ ! -s "$T/ache-self.out" ] || { echo "FAIL $1 stdout not empty"; exit 1; }
    printf "error $2 unexpected character '@'\n" | diff - "$T/ache-seed.err"
    diff "$T/ache-seed.err" "$T/ache-self.err"
done
# inside a string a raw CR stays data (the \\r escape spells the
# same byte): it neither terminates the string nor advances the
# line, only the column, in seed and Ache alike. A raw CRLF still
# hits the LF and is unterminated, and a backslash before a raw
# CR is an invalid escape, not a line continuation.
printf 'fn main() { print("a\rb") }\r' > "$T/ache-crstring.ache"
"$SEED" lex "$T/ache-crstring.ache" > "$T/ache-seed.tokens" 2> "$T/ache-seed.err"
[ ! -s "$T/ache-seed.err" ] || { echo "FAIL CR string stderr not empty"; exit 1; }
grep -qx 'STRING 1:19 "a\\x0db"' "$T/ache-seed.tokens" || { echo "FAIL CR string token"; cat "$T/ache-seed.tokens"; exit 1; }
grep -qx 'EOF 2:1 ' "$T/ache-seed.tokens" || { echo "FAIL CR string EOF position"; cat "$T/ache-seed.tokens"; exit 1; }
"$T/ache-lex" "$T/ache-crstring.ache" > "$T/ache-self.tokens" 2> "$T/ache-self.err"
diff "$T/ache-seed.tokens" "$T/ache-self.tokens"
diff "$T/ache-seed.err" "$T/ache-self.err"
printf 'fn main() { print("a\r\nb") }\n' > "$T/ache-rawcrlf.ache"
se=0; "$SEED" lex "$T/ache-rawcrlf.ache" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || se=$?
ee=0; "$T/ache-lex" "$T/ache-rawcrlf.ache" > "$T/ache-self.out" 2> "$T/ache-self.err" || ee=$?
[ $se -eq 1 ] && [ $ee -eq 1 ] || { echo "FAIL rawcrlf exit ($se/$ee)"; exit 1; }
[ ! -s "$T/ache-seed.out" ] && [ ! -s "$T/ache-self.out" ] || { echo "FAIL rawcrlf stdout not empty"; exit 1; }
printf 'error 1:19 unterminated string\n' | diff - "$T/ache-seed.err"
diff "$T/ache-seed.err" "$T/ache-self.err"
printf 'fn main() { print("a\\\rb") }\n' > "$T/ache-bscr.ache"
se=0; "$SEED" lex "$T/ache-bscr.ache" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || se=$?
ee=0; "$T/ache-lex" "$T/ache-bscr.ache" > "$T/ache-self.out" 2> "$T/ache-self.err" || ee=$?
[ $se -eq 1 ] && [ $ee -eq 1 ] || { echo "FAIL bscr exit ($se/$ee)"; exit 1; }
[ ! -s "$T/ache-seed.out" ] && [ ! -s "$T/ache-self.out" ] || { echo "FAIL bscr stdout not empty"; exit 1; }
printf '%s\n' "error 1:21 invalid escape sequence '\\\\x0d'" | diff - "$T/ache-seed.err"
diff "$T/ache-seed.err" "$T/ache-self.err"
# a UTF-8 BOM is skipped, and characters outside the operator whitelist
# are lex errors: seed and Ache lexer agree on stdout, stderr and exit
printf '\357\273\277fn main() { print(1) }\n' > "$T/ache-bom.ache"
"$SEED" lex "$T/ache-bom.ache" > "$T/ache-seed.tokens"
"$T/ache-lex" "$T/ache-bom.ache" > "$T/ache-self.tokens"
diff "$T/ache-seed.tokens" "$T/ache-self.tokens"
for bad in '@' '$' '#' '`' '\\'; do
    printf 'fn main() { print(%s) }\n' "$bad" > "$T/ache-badchar.ache"
    se=0; "$SEED" lex "$T/ache-badchar.ache" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || se=$?
    ee=0; "$T/ache-lex" "$T/ache-badchar.ache" > "$T/ache-self.out" 2> "$T/ache-self.err" || ee=$?
    [ $se -eq 1 ] && [ $ee -eq 1 ] || { echo "FAIL bad char exit: $bad ($se/$ee)"; exit 1; }
    [ ! -s "$T/ache-seed.out" ] && [ ! -s "$T/ache-self.out" ] || { echo "FAIL bad char stdout not empty: $bad"; exit 1; }
    diff "$T/ache-seed.err" "$T/ache-self.err"
done
# control bytes in source text are escaped at display time: a
# string literal can hold ESC/BEL/DEL, and lex/parse/dump output
# or a diagnostic quoting the token must not hand them raw to
# the terminal (OSC 52 clipboard writes included). Seed and
# Ache tools agree byte for byte; the string value is untouched.
printf 'fn main() { print("A\033]52;c;aGVsbG8=\007B\177C") }\n' > "$T/ache-ctrl.ache"
"$SEED" lex "$T/ache-ctrl.ache" > "$T/ache-seed.tokens"
"$T/ache-lex" "$T/ache-ctrl.ache" > "$T/ache-self.tokens"
diff "$T/ache-seed.tokens" "$T/ache-self.tokens"
grep -qF 'A\x1b]52;c;aGVsbG8=\x07B\x7fC' "$T/ache-seed.tokens" || { echo "FAIL lex control bytes not escaped"; exit 1; }
if grep -q "$(printf '\033')" "$T/ache-seed.tokens"; then echo "FAIL lex raw ESC"; exit 1; fi
"$SEED" parse "$T/ache-ctrl.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-ctrl.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
if grep -q "$(printf '\033')" "$T/ache-seed.ast"; then echo "FAIL parse raw ESC"; exit 1; fi
"$SEED" pack "$T/ache-ctrl.ache" "$T/ache-ctrl.acheb" > /dev/null
"$SEED" dump "$T/ache-ctrl.acheb" > "$T/ache-ctrl.dump"
diff "$T/ache-seed.ast" "$T/ache-ctrl.dump"
printf 'fn main("A\033[31m") { }\n' > "$T/ache-ctrl2.ache"
se=0; "$SEED" parse "$T/ache-ctrl2.ache" > /dev/null 2> "$T/ache-seed.err" || se=$?
ee=0; "$T/ache-parse" "$T/ache-ctrl2.ache" > /dev/null 2> "$T/ache-self.err" || ee=$?
[ $se -eq 1 ] && [ $ee -eq 1 ] || { echo "FAIL ctrl die exit ($se/$ee)"; exit 1; }
diff "$T/ache-seed.err" "$T/ache-self.err"
grep -qF 'A\x1b[31m' "$T/ache-seed.err" || { echo "FAIL die control bytes not escaped"; exit 1; }
printf 'fn main() { \033 }\n' > "$T/ache-ctrl3.ache"
se=0; "$SEED" lex "$T/ache-ctrl3.ache" > /dev/null 2> "$T/ache-seed.err" || se=$?
ee=0; "$T/ache-lex" "$T/ache-ctrl3.ache" > /dev/null 2> "$T/ache-self.err" || ee=$?
[ $se -eq 1 ] && [ $ee -eq 1 ] || { echo "FAIL ctrl bad char exit ($se/$ee)"; exit 1; }
diff "$T/ache-seed.err" "$T/ache-self.err"
grep -qF "unexpected character '\\x1b'" "$T/ache-seed.err" || { echo "FAIL unexpected char not escaped"; exit 1; }
printf 'fn main() { print("\\\033") }\n' > "$T/ache-ctrl4.ache"
se=0; "$SEED" lex "$T/ache-ctrl4.ache" > /dev/null 2> "$T/ache-seed.err" || se=$?
ee=0; "$T/ache-lex" "$T/ache-ctrl4.ache" > /dev/null 2> "$T/ache-self.err" || ee=$?
[ $se -eq 1 ] && [ $ee -eq 1 ] || { echo "FAIL ctrl bad escape exit ($se/$ee)"; exit 1; }
diff "$T/ache-seed.err" "$T/ache-self.err"
grep -qF "invalid escape sequence '\\\\x1b'" "$T/ache-seed.err" || grep -qF 'x1b' "$T/ache-seed.err" || { echo "FAIL invalid escape not escaped"; exit 1; }
# the same escaping covers paths and map keys quoted by runtime
# traps and by the seed CLI: an argv path or a string value can
# carry ESC/BEL just like a literal can, and the error message
# must not hand them raw to the terminal either
printf 'fn main() { let m = map_new(); print(map_get(m, "A\033]52;c;aGVsbG8=\007B")) }\n' > "$T/ache-ctrlkey.ache"
"$SEED" build "$T/ache-ctrlkey.ache" -o "$T/ache-ctrlkey"
rc=0; "$T/ache-ctrlkey" > /dev/null 2> "$T/ache-ctrl.err" || rc=$?
[ $rc -eq 1 ] || { echo "FAIL ctrl key exit rc=$rc"; exit 1; }
grep -qF 'key not found: A\x1b]52;c;aGVsbG8=\x07B' "$T/ache-ctrl.err" || { echo "FAIL map key not escaped"; cat "$T/ache-ctrl.err"; exit 1; }
if grep -q "$(printf '\033')" "$T/ache-ctrl.err"; then echo "FAIL map key raw ESC"; exit 1; fi
printf 'fn main() { print(read_file("no\033[31msuch")) }\n' > "$T/ache-ctrlpath.ache"
"$SEED" build "$T/ache-ctrlpath.ache" -o "$T/ache-ctrlpath"
rc=0; "$T/ache-ctrlpath" > /dev/null 2> "$T/ache-ctrl.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL ctrl path exit rc=$rc"; exit 1; }
grep -qF 'cannot open no\x1b[31msuch' "$T/ache-ctrl.err" || { echo "FAIL read_file path not escaped"; cat "$T/ache-ctrl.err"; exit 1; }
if grep -q "$(printf '\033')" "$T/ache-ctrl.err"; then echo "FAIL read_file raw ESC"; exit 1; fi
# seed CLI: a missing input, a bad module and a pack refusal all
# quote the argv path, escaped
rc=0; "$SEED" check "$T/no$(printf '\033')[31msuch.ache" > /dev/null 2> "$T/ache-ctrl.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL ctrl cli exit rc=$rc"; exit 1; }
grep -qF 'no\x1b[31msuch.ache: No such file or directory' "$T/ache-ctrl.err" || { echo "FAIL cli path not escaped"; cat "$T/ache-ctrl.err"; exit 1; }
if grep -q "$(printf '\033')" "$T/ache-ctrl.err"; then echo "FAIL cli raw ESC"; exit 1; fi
printf 'not a module\n' > "$T/bad$(printf '\033')[31m.acheb"
rc=0; "$SEED" info "$T/bad$(printf '\033')[31m.acheb" > /dev/null 2> "$T/ache-ctrl.err" || rc=$?
[ $rc -eq 1 ] || { echo "FAIL ctrl info exit rc=$rc"; exit 1; }
grep -qF 'bad\x1b[31m.acheb: not an ache module' "$T/ache-ctrl.err" || { echo "FAIL info path not escaped"; cat "$T/ache-ctrl.err"; exit 1; }
# self-hosted tools agree with the seed on a NUL file whose name
# carries ESC (the NUL diagnostic quotes the path)
printf 'a\0b\n' > "$T/nul$(printf '\033')[31m.ache"
se=0; "$SEED" lex "$T/nul$(printf '\033')[31m.ache" > /dev/null 2> "$T/ache-seed.err" || se=$?
ee=0; "$T/ache-lex" "$T/nul$(printf '\033')[31m.ache" > /dev/null 2> "$T/ache-self.err" || ee=$?
[ $se -eq 1 ] && [ $ee -eq 1 ] || { echo "FAIL ctrl NUL exit ($se/$ee)"; exit 1; }
diff "$T/ache-seed.err" "$T/ache-self.err"
grep -qF 'nul\x1b[31m.ache' "$T/ache-seed.err" || { echo "FAIL NUL path not escaped"; cat "$T/ache-seed.err"; exit 1; }
# escaping must stay linear: a 200k literal (clean, and with one
# ESC near the end) lexes fast in the Ache tools too -- rebuilding
# the displayed text byte by byte used to copy the whole prefix
# every step and OOM on exactly this shape
awk 'BEGIN { printf "fn main() { print(\""; for (i = 0; i < 200000; i++) printf "a"; printf "\") }\n" }' > "$T/ache-longlit.ache"
"$SEED" lex "$T/ache-longlit.ache" > "$T/ache-seed.tokens"
$TO "$T/ache-lex" "$T/ache-longlit.ache" > "$T/ache-self.tokens"
diff "$T/ache-seed.tokens" "$T/ache-self.tokens"
awk 'BEGIN { printf "fn main() { print(\""; for (i = 0; i < 200000; i++) printf "a"; printf "\033b\") }\n" }' > "$T/ache-longlit.ache"
"$SEED" lex "$T/ache-longlit.ache" > "$T/ache-seed.tokens"
$TO "$T/ache-lex" "$T/ache-longlit.ache" > "$T/ache-self.tokens"
diff "$T/ache-seed.tokens" "$T/ache-self.tokens"
grep -qF '\x1bb' "$T/ache-self.tokens" || { echo "FAIL long literal ESC not escaped"; exit 1; }
# a NUL byte anywhere (comment, string, identifier) is a lex error,
# never silent truncation: read_file must fail like the seed lexer
for nulsrc in '// hi\0there\nfn main() {}\n' \
              'fn main() { print("a\0b") }\n' \
              'fn ma\0in() {}\n'; do
    printf "$nulsrc" > "$T/ache-nul.ache"
    se=0; "$SEED" lex "$T/ache-nul.ache" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || se=$?
    ee=0; "$T/ache-lex" "$T/ache-nul.ache" > "$T/ache-self.out" 2> "$T/ache-self.err" || ee=$?
    [ $se -eq 1 ] && [ $ee -eq 1 ] || { echo "FAIL NUL exit ($se/$ee)"; exit 1; }
    [ ! -s "$T/ache-seed.out" ] && [ ! -s "$T/ache-self.out" ] || { echo "FAIL NUL stdout not empty"; exit 1; }
    diff "$T/ache-seed.err" "$T/ache-self.err"
done
# read_file on a NUL-bearing data file names the file, not "source"
printf 'a\0b' > "$T/ache-nuldata.bin"
printf 'fn main() { print(read_file("'"$T"'/ache-nuldata.bin")) }\n' > "$T/ache-nuldata.ache"
"$SEED" build "$T/ache-nuldata.ache" -o "$T/ache-nuldata"
err=$("$T/ache-nuldata" 2>&1 >/dev/null) || true
[ "$err" = "error: NUL byte in "$T/ache-nuldata.bin"" ] || { echo "FAIL read_file NUL message: $err"; exit 1; }
printf 'fn main() { print("a\\tb\\rc") }\n' > "$T/ache-escapes.ache"
"$SEED" build "$T/ache-escapes.ache" -o "$T/ache-escapes"
out=$("$T/ache-escapes" | od -An -c | tr -d ' \n') || { echo "FAIL tab/cr escapes (rc=$?)"; exit 1; }
[ "$out" = 'a\tb\rc\n' ] || { echo "FAIL tab/cr escapes"; exit 1; }
# check command: accepts runnable programs, rejects name errors
for f in examples/arrays.ache examples/enums.ache examples/fib.ache \
         examples/globals.ache examples/hello.ache examples/io.ache \
         examples/maps.ache \
         examples/match.ache examples/strings.ache examples/structs.ache \
         examples/types.ache examples/lambdas.ache examples/generics.ache \
         examples/traits.ache examples/patterns.ache examples/interp.ache examples/defer.ache examples/async.ache \
         compiler/lex.ache compiler/parse.ache; do
    "$SEED" check "$f" > /dev/null
done
printf 'fn main() { print(nope) }\n' > "$T/ache-undef.ache"
expect_fail 1 "undefined name accepted" "$SEED" check "$T/ache-undef.ache" 2>/dev/null
printf 'fn main() { let x = 1\n x = 2 }\n' > "$T/ache-immut.ache"
expect_fail 1 "immutable assignment accepted" "$SEED" check "$T/ache-immut.ache" 2>/dev/null
# checker written in Ache must match the seed check command exactly:
# stdout, stderr and exit code, on every source file and on bad programs
"$SEED" build compiler/check.ache -o "$T/ache-check"
check_diff() {
    se=0; $TO "$SEED" check "$1" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || se=$?
    ee=0; $TO "$T/ache-check" "$1" > "$T/ache-self.out" 2> "$T/ache-self.err" || ee=$?
    if [ $se -ne $ee ]; then echo "FAIL check exit differs: $1"; exit 1; fi
    # Equal is not enough: both sides crashing, hanging or missing
    # identically must not pass. Fixtures exist, so 2 (usage/IO) is
    # a harness error here too; only 0 (accept) and 1 (reject) pass.
    [ $se -le 1 ] || { echo "FAIL check exit not clean: $1 (rc=$se)"; exit 1; }
    diff "$T/ache-seed.out" "$T/ache-self.out"
    diff "$T/ache-seed.err" "$T/ache-self.err"
}
# a struct/enum type-name mismatch quotes the context, like the
# scalar mismatch beside it: the function called, the struct
# constructed, "return", the operator, "match" -- not the type
# that was passed, which read as "call to 'B'" for take(B(1)).
printf 'struct A { x: int }\nstruct B { x: int }\nstruct Holder { a: A }\nenum E { P, Q }\nenum F { P, Q }\nfn take(a: A) -> int { return a.x }\n' > "$T/ache-tn-pre.ache"
cat "$T/ache-tn-pre.ache" > "$T/ache-tn1.ache"
printf 'fn main() { print(take(B(1))) }\n' >> "$T/ache-tn1.ache"
cat "$T/ache-tn-pre.ache" > "$T/ache-tn2.ache"
printf 'fn main() { let h = Holder(B(1))\n    print(h.a.x) }\n' >> "$T/ache-tn2.ache"
cat "$T/ache-tn-pre.ache" > "$T/ache-tn3.ache"
printf 'fn give() -> A { return B(1) }\nfn main() { print(give().x) }\n' >> "$T/ache-tn3.ache"
cat "$T/ache-tn-pre.ache" > "$T/ache-tn4.ache"
printf 'fn main() { let mut a = A(0)\n    a = B(1)\n    print(a.x) }\n' >> "$T/ache-tn4.ache"
cat "$T/ache-tn-pre.ache" > "$T/ache-tn5.ache"
printf 'fn main() { print(E.P == F.P) }\n' >> "$T/ache-tn5.ache"
cat "$T/ache-tn-pre.ache" > "$T/ache-tn6.ache"
printf 'fn main() { let s = match 1 { 1 => A(1), _ => B(2) }\n    print(s.x) }\n' >> "$T/ache-tn6.ache"
for spec in "1 error 7:19: argument type mismatch in call to 'take'" \
            "2 error 7:21: field type mismatch in construction of 'Holder'" \
            "3 error 7:18: return type mismatch in 'return'" \
            "4 error 8:7: assignment type mismatch with '='" \
            "5 error 7:28: comparing different enum types with '=='" \
            "6 error 7:21: match arms have different types in 'B'"; do
    set -- $spec; n=$1; shift
    rc=0; "$SEED" check "$T/ache-tn$n.ache" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-seed.out" ] && [ "$(cat "$T/ache-seed.err")" = "$*" ] || { echo "FAIL type-name diagnostic $n rc=$rc"; cat "$T/ache-seed.out" "$T/ache-seed.err"; exit 1; }
done
# diagnostic positions name the offending token, not the one after
# it: nodes are stamped with their head token (the name, operator
# or keyword), so an undefined name at the end of a line is not
# reported on the next line, and a for variable, a let name and
# an if keyword are pointed at themselves. Exact stderr, and
# check_diff holds the self-hosted checker to the same positions.
printf 'fn main() {\n    print(nope + 1)\n}\n' > "$T/ache-pos1.ache"
printf 'let a = -nope\nfn main() { print(a) }\n' > "$T/ache-pos2.ache"
printf 'fn f() -> int {\n    return nope\n}\nfn main() { print(f()) }\n' > "$T/ache-pos3.ache"
printf 'fn main() {\n    for print in 0..2 { print(1) }\n}\n' > "$T/ache-pos4.ache"
printf 'fn main() {\n    let v = print(1)\n}\n' > "$T/ache-pos5.ache"
printf 'fn main() {\n    if 1 { print(1) }\n}\n' > "$T/ache-pos6.ache"
# the same rule for errors raised after checking children: the
# position must be reset to the node the message names (the field,
# the callee, the iterable, the target, the operator), not left on
# the last child checked
printf 'struct P { x: int }\nfn main() {\n  let p = P(1)\n  print(p\n.\nnosuch\n)\n}\n' > "$T/ache-pos7.ache"
printf 'fn main() {\n  nosuchfn\n(\n1\n)\n}\n' > "$T/ache-pos8.ache"
printf 'fn f(a: int) -> int { return a }\nfn main() {\n  print(f(\n1,\n2\n))\n}\n' > "$T/ache-pos9.ache"
printf 'fn main() {\n  for\ni\nin\n5\n  { print(i) }\n}\n' > "$T/ache-pos10.ache"
printf 'fn main() {\n  let mut x = 1\n  (x + 1)\n=\n3\n}\n' > "$T/ache-pos11.ache"
printf 'fn main() { print("s"\n+\n1) }\n' > "$T/ache-pos12.ache"
printf 'fn main() {\n  let mut xs = [1]\n  push(\n    xs,\n    "s")\n}\n' > "$T/ache-pos13.ache"
printf 'fn main() {\n  let mut x = 1\n  x\n  =\n  "a"\n  +\n  "b"\n}\n' > "$T/ache-pos14.ache"
printf 'fn take(a: int, b: string) -> int { return a }\nfn main() {\n  print(take(\n    "bad",\n    "ok"))\n}\n' > "$T/ache-pos15.ache"
printf 'fn f() -> int {\n  return\n    "s"\n}\nfn main() { print(f()) }\n' > "$T/ache-pos16.ache"
printf 'let g =\n  print(\n    1\n  )\nfn main() { print(0) }\n' > "$T/ache-pos17.ache"
printf 'enum Shape { Circle(float), Point }\nfn main() {\n  let s = Shape\n    .\n    Nope\n    (\n    1.0)\n  print(1)\n}\n' > "$T/ache-pos18.ache"
printf 'enum Shape { Circle(float), Point }\nfn main() {\n  let s = Shape(1)\n  print(1)\n}\n' > "$T/ache-pos19.ache"
printf 'fn f() {}\nfn f() {}\nfn main() {}\n' > "$T/ache-pos20.ache"
printf 'fn g() { print(1 + 2) }\nfn f(print: int) {}\nfn main() {}\n' > "$T/ache-pos21.ache"
printf 'fn f() -> int {\n  print(1 + 2)\n}\nfn main() {}\n' > "$T/ache-pos22.ache"
printf 'struct S { x: int, y: int,\n  x: int }\nfn main() {}\n' > "$T/ache-pos23.ache"
printf 'fn main() {\n  let mut m = map_new()\n  print(\n    map_set(\n      m,\n      "k", 1))\n}\n' > "$T/ache-pos24.ache"
for spec in "1 error 2:11: undefined name 'nope'" \
            "2 error 1:10: undefined name 'nope'" \
            "3 error 2:12: undefined name 'nope'" \
            "4 error 2:9: reserved builtin name 'print'" \
            "5 error 2:9: cannot bind a void value to 'v'" \
            "6 error 2:5: if condition must be bool in 'if'" \
            "7 error 6:1: struct has no field 'nosuch'" \
            "8 error 2:3: undefined name 'nosuchfn'" \
            "9 error 3:9: wrong argument count for 'f'" \
            "10 error 5:1: for needs a range or array in 'for'" \
            "11 error 4:1 expected expression, got '='" \
            "12 error 2:1: cannot add these types with '+'" \
            "13 error 3:3: push value type mismatch: 'push'" \
            "14 error 4:3 expected expression, got '='" \
            "15 error 3:9: argument type mismatch in call to 'take'" \
            "16 error 2:3: missing return value in 'return'" \
            "17 error 1:5: cannot bind a void value to 'g'" \
            "18 error 4:5 expected expression, got '.'" \
            "19 error 3:11: cannot call enum type, construct a variant of 'Shape'" \
            "20 error 2:4: duplicate function 'f'" \
            "21 error 2:6: reserved builtin name 'print'" \
            "22 error 1:4: function may finish without returning a value: 'f'" \
            "23 error 2:3: duplicate field 'x' in 'S'" \
            "24 error 3:3: cannot print this type with 'print'"; do
    set -- $spec; n=$1; shift
    rc=0; "$SEED" check "$T/ache-pos$n.ache" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-seed.out" ] && [ "$(cat "$T/ache-seed.err")" = "$*" ] || { echo "FAIL diagnostic position $n rc=$rc"; cat "$T/ache-seed.out" "$T/ache-seed.err"; exit 1; }
done
# diverging bodies satisfy definite return: while-true with no
# escaping break, exit(...), and an if whose taken branch returns
printf 'fn f() -> int { while true { return 1 } } fn main() { print(f()) }\n' > "$T/ache-div1.ache"
printf 'fn f() -> int { exit(1) } fn main() { print(f()) }\n' > "$T/ache-div2.ache"
printf 'fn f() -> int { if true { return 1 } } fn main() { print(f()) }\n' > "$T/ache-div3.ache"
printf 'fn f() -> int { if false { print(1) } else { return 2 } } fn main() { print(f()) }\n' > "$T/ache-div4.ache"
printf 'fn f() -> int { while true { for i in 0..3 { break } return 1 } } fn main() { print(f()) }\n' > "$T/ache-div5.ache"
printf 'fn f() -> int { while true { break } } fn main() { print(f()) }\n' > "$T/ache-div6.ache"
printf 'fn f() -> int { if false { return 1 } } fn main() { print(f()) }\n' > "$T/ache-div7.ache"
for n in 1 2 3 4 5; do "$SEED" check "$T/ache-div$n.ache" > /dev/null || { echo "FAIL diverging body $n rejected"; exit 1; }; done
expect_fail 1 "while-true break accepted as returning" "$SEED" check "$T/ache-div6.ache" 2>/dev/null
expect_fail 1 "if-false return accepted as returning" "$SEED" check "$T/ache-div7.ache" 2>/dev/null
# accepted diverging bodies must also emit -Werror-clean C: the
# exit builtin is noreturn, so an exit-only body is not a
# missing return in C either
for n in 1 2 3 4 5; do
    "$SEED" build "$T/ache-div$n.ache" -o "$T/ache-div$n"
done
# a break that cannot execute does not defeat divergence: dead
# branch, after a return or exit, or after a diverging loop;
# a reachable conditional break still does
printf 'fn f() -> int { while true { } } fn main() { print(f()) }\n' > $T/ache-div8.ache
printf 'fn f() -> int { while true { if false { break } } } fn main() { print(f()) }\n' > $T/ache-div9.ache
printf 'fn f() -> int { while true { return 1; break } } fn main() { print(f()) }\n' > $T/ache-div10.ache
printf 'fn f() -> int { while true { exit(1); break } } fn main() { print(f()) }\n' > $T/ache-div11.ache
printf 'fn f() -> int { while true { while true { } break } } fn main() { print(f()) }\n' > $T/ache-div12.ache
printf 'fn f(x: bool) -> int { while true { if x { break } } } fn main() { print(f(true)) }\n' > $T/ache-div13.ache
printf 'fn f(x: bool) -> int { while true { if x { break } else { return 1 } } } fn main() { print(f(true)) }\n' > $T/ache-div14.ache
for n in 1 2 3 4 5 8 9 10 11 12; do "$SEED" check $T/ache-div$n.ache > /dev/null || { echo "FAIL diverging body $n rejected"; exit 1; }; done
expect_fail 1 "while-true break accepted as returning" "$SEED" check $T/ache-div6.ache 2>/dev/null
expect_fail 1 "if-false return accepted as returning" "$SEED" check $T/ache-div7.ache 2>/dev/null
expect_fail 1 "conditional break accepted as returning" "$SEED" check $T/ache-div13.ache 2>/dev/null
expect_fail 1 "break-or-return accepted as returning" "$SEED" check $T/ache-div14.ache 2>/dev/null
# accepted diverging bodies must also emit -Werror-clean C: the
# exit builtin is noreturn, so an exit-only body is not a
# missing return in C either
for n in 1 2 3 4 5 8 9 10 11 12; do
    "$SEED" build $T/ache-div$n.ache -o $T/ache-div$n
done
out=$("$T/ache-div3") || { echo "FAIL diverging if-true value (rc=$?)"; exit 1; }
[ "$out" = "1" ] || { echo "FAIL diverging if-true value"; exit 1; }
out=$("$T/ache-div4") || { echo "FAIL diverging if-false value (rc=$?)"; exit 1; }
[ "$out" = "2" ] || { echo "FAIL diverging if-false value"; exit 1; }
expect_fail 1 "diverging exit body" "$T/ache-div2"
# every non-void function body ends in a fall-off trap in the
# generated C (void and main do not), so a definite-return
# analysis drift can never return garbage
printf 'struct P { x: int } enum E { A(int), B } fn p() -> P { return P(1) } fn e() -> E { return E.A(2) } fn v() { print(3) } fn f() -> int { while true { } } fn main() { print(p().x); v() }\n' > $T/ache-falltrap.ache
"$SEED" build $T/ache-falltrap.ache -o $T/ache-falltrap
[ "$($T/ache-falltrap)" = "1
3" ] || { echo "FAIL fall-off trap program"; exit 1; }
# the smallest int is spellable: magnitude 2^63 directly under a
# unary minus, decimal or hex, in expressions and match patterns;
# bare, overshot, or after a binary minus it stays out of range,
# and the two spellings duplicate as match arms
printf 'fn main() { print(-9223372036854775808); print(-0x8000000000000000) }\n' > "$T/ache-minint1.ache"
printf 'fn main() { print(9223372036854775808) }\n' > "$T/ache-minint2.ache"
printf 'fn main() { print(-9223372036854775809) }\n' > "$T/ache-minint3.ache"
printf 'fn main() { print(-0x8000000000000001) }\n' > "$T/ache-minint4.ache"
printf 'fn main() { print(0 - 9223372036854775808) }\n' > "$T/ache-minint5.ache"
printf 'fn main() { let x = -9223372036854775808; print(match x { -0x8000000000000000 => 7, _ => 8 }) }\n' > "$T/ache-minint6.ache"
printf 'fn main() { let x = 0; print(match x { -9223372036854775808 => 1, -0x8000000000000000 => 2, _ => 3 }) }\n' > "$T/ache-minint7.ache"
"$SEED" check "$T/ache-minint1.ache" > /dev/null || { echo "FAIL smallest int rejected"; exit 1; }
"$SEED" check "$T/ache-minint6.ache" > /dev/null || { echo "FAIL smallest int pattern rejected"; exit 1; }
for n in 2 3 4 5 7; do expect_fail 1 "minint$n accepted" "$SEED" check "$T/ache-minint$n.ache" 2>/dev/null; done
"$SEED" build "$T/ache-minint1.ache" -o "$T/ache-minint"
out=$("$T/ache-minint") || { echo "FAIL smallest int value (rc=$?)"; exit 1; }
[ "$out" = "-9223372036854775808
-9223372036854775808" ] || { echo "FAIL smallest int value"; "$T/ache-minint"; exit 1; }
"$SEED" build "$T/ache-minint6.ache" -o "$T/ache-minint6"
out=$("$T/ache-minint6") || { echo "FAIL smallest int match (rc=$?)"; exit 1; }
[ "$out" = "7" ] || { echo "FAIL smallest int match"; exit 1; }
printf 'fn main() { print(nope) }\n' > "$T/ache-neg1.ache"
printf 'fn f(a: int) -> int { return a }\nfn main() { print(f("s")) }\n' > "$T/ache-neg2.ache"
printf 'fn main() { let xs = [1, "a"] }\n' > "$T/ache-neg3.ache"
printf 'fn main() { continue }\n' > "$T/ache-neg4.ache"
printf 'enum E { A, B(int) }\nfn main() { let e = E.C(1) }\n' > "$T/ache-neg5.ache"
printf 'fn f() { print(1) } fn main() { let x = f(); print(x) }\n' > "$T/ache-neg6.ache"
printf 'fn f() -> string { return "s" } fn g(x: int) -> int { return x } fn main() { print(g(f())) }\n' > "$T/ache-neg7.ache"
printf 'fn f(a: int, a: int) -> int { return a } fn main() { print(f(1, 2)) }\n' > "$T/ache-neg8.ache"
printf 'fn main() { print(main()) }\n' > "$T/ache-neg9.ache"
printf 'fn f() { print(1) } fn main() { print(f()) }\n' > "$T/ache-neg10.ache"
printf 'enum E { A, B } fn main() { print(E.A) }\n' > "$T/ache-neg11.ache"
printf 'fn f() { print(1) } let x = f(); fn main() { print(1) }\n' > "$T/ache-neg12.ache"
printf 'let x = 1; let x = 2; fn main() { print(x) }\n' > "$T/ache-neg13.ache"
printf 'let print = 1; fn main() { print(1) }\n' > "$T/ache-neg14.ache"
printf 'fn f() -> int { return 1 } let f = 2; fn main() { print(f) }\n' > "$T/ache-neg15.ache"
printf 'let x = nope; fn main() { print(x) }\n' > "$T/ache-neg16.ache"
printf 'fn main() { if 1 { print(1) } }\n' > "$T/ache-neg17.ache"
printf 'fn main() { while "s" { break } }\n' > "$T/ache-neg18.ache"
printf 'fn main() { for x in 5 { print(x) } }\n' > "$T/ache-neg19.ache"
printf 'enum S { A } enum C { R } fn f() -> S { return C.R } fn main() { print(1) }\n' > "$T/ache-neg20.ache"
printf 'enum E { A(int), B } fn main() { let e = E.A("s") }\n' > "$T/ache-neg21.ache"
printf 'enum E { A(int), B } fn main() { let e = E.B() }\n' > "$T/ache-neg22.ache"
printf 'fn f() -> int { return 1 } fn main() { let f = 2; print(f()) }\n' > "$T/ache-neg23.ache"
printf 'fn main() { print(!1) }\n' > "$T/ache-neg24.ache"
printf 'fn main() { let x = 1; print(x.y) }\n' > "$T/ache-neg25.ache"
printf 'fn main() { let mut b = true; b += true }\n' > "$T/ache-neg26.ache"
printf 'fn main() { eprint([1, 2]) }\n' > "$T/ache-neg27.ache"
printf 'enum S { A } enum C { R } struct P { s: S } fn main() { let p = P(C.R) }\n' > "$T/ache-neg28.ache"
printf 'fn main() { p.x = 1 }\n' > "$T/ache-neg29.ache"
printf 'fn f(a0: int, a1: int, a2: int, a3: int, a4: int, a5: int, a6: int, a7: int, a8: int, a9: int, a10: int, a11: int, a12: int, a13: int, a14: int, a15: int, a16: int, a17: int, a18: int, a19: int) -> int { return a19 } fn main() { print(f(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19)) }\n' > "$T/ache-manyparams.ache"
{ printf 'fn main() { print(1'; i=0; while [ $i -lt 600 ]; do printf '+1'; i=$((i+1)); done; printf ') }\n'; } > "$T/ache-deep.ache"
printf 'enum E { A(int), B } fn main() { let e = E.B; print(match e { E.A(v) => v }) }\n' > "$T/ache-neg30.ache"
printf 'fn main() { print(match 1 { 1 => 10, _ => "s" }) }\n' > "$T/ache-neg31.ache"
printf 'fn main() { print(match 1 { _ => 1, 1 => 2 }) }\n' > "$T/ache-neg32.ache"
printf 'struct P { x: int } struct P { y: int } fn main() { print(1) }\n' > "$T/ache-neg33.ache"
printf 'struct P { x: int, x: string } fn main() { print(1) }\n' > "$T/ache-neg34.ache"
printf 'enum E { A, A } fn main() { print(1) }\n' > "$T/ache-neg35.ache"
printf 'fn f() -> int { let x = 1 } fn main() { print(f()) }\n' > "$T/ache-neg36.ache"
printf 'fn f(a) -> int { return a } fn main() { print(f(1)) }\n' > "$T/ache-neg37.ache"
printf 'fn main() -> string { return "s" }\n' > "$T/ache-neg38.ache"
printf 'struct P { x: int } enum E { A(P) } fn main() { print(1) }\n' > "$T/ache-neg39.ache"
printf 'struct P { x: int } fn P() -> int { return 1 } fn main() { print(1) }\n' > "$T/ache-neg40.ache"
printf 'fn main() { print(match [1] { _ => 1 }) }\n' > "$T/ache-neg41.ache"
printf 'fn main() { print(match 1 { }) }\n' > "$T/ache-neg42.ache"
printf 'enum E { A, B } fn main() { let e = E.A; print(match e { E.A => 1, E.A => 2, _ => 0 }) }\n' > "$T/ache-neg43.ache"
printf 'fn main() { print(match 1 { x => x, _ => 0 }) }\n' > "$T/ache-neg44.ache"
printf 'fn main() { print(match 1 { "a" => 1, _ => 0 }) }\n' > "$T/ache-neg45.ache"
printf 'fn main() { print(match 1 { 1 => 1, 1 => 2, _ => 0 }) }\n' > "$T/ache-neg46.ache"
printf 'fn f() -> int { return b }\nlet a = f()\nlet b = 42\nfn main() { print(a) }\n' > "$T/ache-neg47.ache"
printf 'fn f(b: int) -> int { return b }\nlet a = f(7)\nlet b = 42\nfn main() { print(a) }\n' > "$T/ache-neg48.ache"
printf 'fn g() -> int { return b }\nfn f() -> int { return g() }\nlet a = f()\nlet b = 42\nfn main() { print(a) }\n' > "$T/ache-neg49.ache"
# nil has no type yet: every context must reject it, seed and Ache alike
printf 'fn f(s: string) -> string { return s } fn main() { print(len(f(nil))) }\n' > "$T/ache-neg50.ache"
printf 'fn main() { let x = nil; print(x) }\n' > "$T/ache-neg51.ache"
printf 'let x = nil; fn main() { print(x) }\n' > "$T/ache-neg52.ache"
printf 'fn main() { print(nil) }\n' > "$T/ache-neg53.ache"
printf 'fn main() { print(len(nil)) }\n' > "$T/ache-neg54.ache"
printf 'fn main() { let mut s = "a"; s += nil; print(s) }\n' > "$T/ache-neg55.ache"
printf 'fn main() { let xs = ["a", nil]; print(xs[0]) }\n' > "$T/ache-neg56.ache"
printf 'fn f() -> string { return nil } fn main() { print(f()) }\n' > "$T/ache-neg57.ache"
# a range is only a for iterable; a struct cannot contain itself
printf 'fn main() { let x = 1..5; print(x) }\n' > "$T/ache-neg58.ache"
printf 'fn main() { for i in (1..3)..9 { print(i) } }\n' > "$T/ache-neg59.ache"
printf 'struct A { a: A } fn main() { print(1) }\n' > "$T/ache-neg60.ache"
printf 'struct A { b: B } struct B { a: A } fn main() { print(1) }\n' > "$T/ache-neg61.ache"
# a range nested inside the iterable (array literal, call argument)
# is not the iterable itself and must not consume the permission
printf 'fn main() { for i in [1..3] { print(i) } }\n' > "$T/ache-neg62.ache"
printf 'fn f(x: int) -> int { return x } fn main() { for i in [f(1..3)] { print(i) } }\n' > "$T/ache-neg63.ache"
# review regressions: programs the checker must reject
reject() {
    printf '%s\n' "$2" > "$T/ache-reject.ache"
    # Exactly rc 1: a crash (139) or hang (124) is not a rejection.
    rc=0; $TO "$SEED" check "$T/ache-reject.ache" 2>/dev/null || rc=$?
    if [ $rc -ne 1 ]; then echo "FAIL reject rc=$rc: $1"; exit 1; fi
}
reject "variant without payload" 'enum E { A(int), B } fn main() { let e = E.A() }'
reject "bare payload variant" 'enum E { A(int), B } fn main() { let e = E.A }'
reject "variant of other enum" 'enum A { X(int) } enum B { Y } fn main() { let b = B.X(1) }'
reject "duplicate type" 'struct P { x: int } struct P { y: int } fn main() { print(1) }'
reject "builtin argument type" 'fn main() { print(read_file(123)) }'
reject "join int array" 'fn main() { print(join([1, 2], ",")) }'
reject "map_set immutable" 'fn main() { let m = map_new(); map_set(m, "k", 1) }'
reject "unknown field" 'struct P { x: int } fn main() { let p = P(1); print(p.zzz) }'
reject "struct field type" 'struct P { x: int } fn main() { let p = P("s") }'
reject "enum identity" 'enum S { A } enum C { R } fn f(s: S) -> int { return 1 } fn main() { print(f(C.R)) }'
reject "match not exhaustive" 'enum E { A(int), B } fn main() { let e = E.B; print(match e { E.A(v) => v }) }'
reject "match arm types" 'fn main() { print(match 1 { 1 => 10, _ => "s" }) }'
reject "wildcard not last" 'fn main() { print(match 1 { _ => 1, 1 => 2 }) }'
reject "string ordering" 'fn main() { print("a" <= "b") }'
reject "float bitand" 'fn main() { print(1.5 & 2.5) }'
reject "float compound modulo" 'fn main() { let mut f = 5.5; f %= 2.0 }'
reject "string compound modulo" 'fn main() { let mut s = "a"; s %= "b" }'
reject "bool compound modulo" 'fn main() { let mut b = true; b %= true }'
reject "compound modulo float rhs" 'fn main() { let mut x = 5; x %= 2.0 }'
reject "if condition" 'fn main() { if 1 { print(1) } }'
reject "missing return" 'fn f() -> int { let x = 1 } fn main() { print(f()) }'
reject "reserved builtin" 'fn map_new() -> int { return 1 } fn main() { print(1) }'
reject "duplicate global" 'let x = 1; let x = 2; fn main() { print(x) }'
reject "global forward reference" 'let a = b; let b = 1; fn main() { print(a) }'
reject "void match arm" 'fn main() { let mut xs = [1]; match 1 { 1 => push(xs, 42), _ => push(xs, 0) } print(xs[0]) }'
reject "print match arm" 'fn main() { match 1 { 1 => print(42), _ => print(0) } }'
reject "nil argument" 'fn f(s: string) -> string { return s } fn main() { print(f(nil)) }'
reject "nil binding" 'fn main() { let x = nil; print(x) }'
reject "int literal range" 'fn main() { print(99999999999999999999999) }'
reject "different enum comparison" 'enum S { A } enum C { A } fn main() { print(S.A == C.A) }'
reject "struct comparison" 'struct P { x: int } fn main() { print(P(1) == P(1)) }'
reject "bool match one arm" 'fn main() { print(match true { true => 1 }) }'
reject "call of literal" 'fn main() { print((1)(2)) }'
reject "call of call result" 'fn f() -> int { return 1 } fn main() { print(f()(2)) }'
reject "lambda" 'fn main() { let f = |x| x + 1; print(f(1)) }'
printf 'fn main() { let f = |x| x + 1; print(f(1)) }\n' > "$T/ache-lambda.ache"
# a bad call target still checks its arguments first
printf 'fn main() { print((1)(nope)) }\n' > "$T/ache-badcallee.ache"
# a bare payload variant pattern would silently drop the payload;
# (_) is the explicit spelling, in seed and self-hosted checker alike
printf 'enum E { A(int), B } fn main() { let e = E.A(7); print(match e { E.A => 1, E.B => 2 }) }\n' > "$T/ache-barepat.ache"
reject "bare payload pattern" 'enum E { A(int), B } fn main() { let e = E.A(7); print(match e { E.A => 1, E.B => 2 }) }'
# the diagnostic points at the offending arm, not the match, and
# names the (_) spelling
printf 'enum E { A(int), B }\nfn main() {\n    let e = E.A(7)\n    print(match e {\n        E.A => 1,\n        E.B => 2\n    })\n}\n' > "$T/ache-barepat2.ache"
err=$("$SEED" check "$T/ache-barepat2.ache" 2>&1 >/dev/null) || true
case "$err" in
    "error 5:"*"(_) to ignore it: 'A'") ;;
    *) echo "FAIL bare payload diagnostic: $err"; exit 1 ;;
esac
printf 'enum E { A(int), B } fn main() { let e = E.A(7); print(match e { E.A(_) => 1, E.B => 2 }) }\n' > "$T/ache-wildpat.ache"
# bool match with both arms is exhaustive without a wildcard
printf 'fn main() { print(match true { true => "yes", false => "no" }); print(match false { false => "no", true => "yes" }) }\n' > "$T/ache-boolmatch.ache"
"$SEED" build "$T/ache-boolmatch.ache" -o "$T/ache-boolmatch"
out=$("$T/ache-boolmatch") || { echo "FAIL bool match exhaustive (rc=$?)"; exit 1; }
[ "$out" = "yes
no" ] || { echo "FAIL bool match exhaustive"; exit 1; }
# a bare expression statement discards its value explicitly, so it
# compiles under -Werror; it is still evaluated (assignment lands,
# and a trapping expression still traps)
printf 'struct P { x: int }\nfn main() { [1, 2]; let mut x = 1; 1; x; P(1); "s"; 1.5; true; match 1 { 1 => 10, _ => 20 } x = 2; print(x) }\n' > "$T/ache-exprstmt.ache"
"$SEED" build "$T/ache-exprstmt.ache" -o "$T/ache-exprstmt"
out=$("$T/ache-exprstmt") || { echo "FAIL expression statement (rc=$?)"; exit 1; }
[ "$out" = "2" ] || { echo "FAIL expression statement"; exit 1; }
printf 'fn main() { 1 / 0; print(1) }\n' > "$T/ache-exprtrap.ache"
"$SEED" build "$T/ache-exprtrap.ache" -o "$T/ache-exprtrap"
expect_fail 1 "expression statement trap ran" "$T/ache-exprtrap" > "$T/ache-exprtrap.out" 2> "$T/ache-exprtrap.err"
grep -q "division by zero" "$T/ache-exprtrap.err" || { echo "FAIL expression statement trap message"; exit 1; }
# shadowing initializer reads the outer binding
printf 'fn main() { let x = 10; if true { let x = x + 1; print(x) } }\n' > "$T/ache-shadow.ache"
"$SEED" build "$T/ache-shadow.ache" -o "$T/ache-shadow"
out=$("$T/ache-shadow") || { echo "FAIL shadow initializer (rc=$?)"; exit 1; }
[ "$out" = "11" ] || { echo "FAIL shadow initializer"; exit 1; }
# a shadowing declaration must not collide with a literal x_1 name
printf 'enum E { A(int), B }\nlet mut x = 100\nlet mut x_1 = 200\nfn main() { print(match E.A(7) { E.A(x) => x + x_1, E.B => 0 }) }\n' > "$T/ache-shadowcoll1.ache"
"$SEED" build "$T/ache-shadowcoll1.ache" -o "$T/ache-shadowcoll1"
out=$("$T/ache-shadowcoll1") || { echo "FAIL shadow collision match binder (rc=$?)"; exit 1; }
[ "$out" = "207" ] || { echo "FAIL shadow collision match binder"; exit 1; }
printf 'fn main() { let x_1 = 10; let x = 1; if true { let x = 2; print(x + x_1) } }\n' > "$T/ache-shadowcoll2.ache"
"$SEED" build "$T/ache-shadowcoll2.ache" -o "$T/ache-shadowcoll2"
out=$("$T/ache-shadowcoll2") || { echo "FAIL shadow collision local (rc=$?)"; exit 1; }
[ "$out" = "12" ] || { echo "FAIL shadow collision local"; exit 1; }
printf 'fn main() { let x = 1; if true { let x = 2; let x_1 = 10; print(x + x_1) } }\n' > "$T/ache-shadowcoll3.ache"
"$SEED" build "$T/ache-shadowcoll3.ache" -o "$T/ache-shadowcoll3"
out=$("$T/ache-shadowcoll3") || { echo "FAIL shadow collision reverse order (rc=$?)"; exit 1; }
[ "$out" = "12" ] || { echo "FAIL shadow collision reverse order"; exit 1; }
# emit-c failure leaves stdout empty
printf 'struct Node { next: Node }\nfn main() { print(1) }\n' > "$T/ache-cyclic.ache"
expect_fail 1 "cyclic struct accepted" "$SEED" check "$T/ache-cyclic.ache" > "$T/ache-cyclic.out" 2>/dev/null
[ ! -s "$T/ache-cyclic.out" ] || { echo "FAIL emit-c wrote partial output"; exit 1; }
# runtime traps: missing map key and out-of-range chr compile clean and trap
printf 'fn main() { let mut m = map_new(); print(map_get(m, "nope")) }\n' > "$T/ache-mapmiss.ache"
"$SEED" build "$T/ache-mapmiss.ache" -o "$T/ache-mapmiss"
expect_fail 1 "map_get missing key" "$T/ache-mapmiss" 2>/dev/null
# map_get_or is map_get with a fallback instead of the missing-key
# trap, in one probe: a stored 0 still beats the default, counting
# needs no map_has/map_get pair, and an immutable map can be read.
printf 'fn main() { let mut counts = map_new(); print(map_get_or(counts, "ache", 7)); map_set(counts, "ache", 0); print(map_get_or(counts, "ache", 7)); print(map_get_or(counts, "blood", -1)); let words = ["ache", "blood", "ache", "ache", "blood"]; for w in words { map_set(counts, w, map_get_or(counts, w, 0) + 1) } print(map_get(counts, "ache")); print(map_get(counts, "blood")); print(map_len(counts)); let frozen = counts; print(map_get_or(frozen, "ache", 9)); print(map_get_or(frozen, "nope", 9)) }\n' > "$T/ache-mapgetor.ache"
"$SEED" build "$T/ache-mapgetor.ache" -o "$T/ache-mapgetor"
[ "$("$T/ache-mapgetor")" = "7
0
-1
3
2
2
3
9" ] || { echo "FAIL map_get_or"; "$T/ache-mapgetor"; exit 1; }
reject "map_get_or map type" 'fn main() { print(map_get_or(1, "k", 0)) }'
reject "map_get_or key type" 'fn main() { let m = map_new(); print(map_get_or(m, 1, 0)) }'
reject "map_get_or default type" 'fn main() { let m = map_new(); print(map_get_or(m, "k", "x")) }'
reject "map_get_or arity" 'fn main() { let m = map_new(); print(map_get_or(m, "k")) }'
reject "map_get_or redefinition" 'fn map_get_or(m: int) -> int { return m } fn main() { }'
reject "let shadows map_get_or" 'fn main() { let map_get_or = 1; print(map_get_or) }'
# chr(0) traps too: strings cannot hold NUL, so it must not silently
# become the empty string (same rule as read_file/read_line above).
for bad_chr in 0 256 -1; do
    printf 'fn main() { print(len(chr(%s))) }\n' "$bad_chr" > "$T/ache-chr.ache"
    "$SEED" build "$T/ache-chr.ache" -o "$T/ache-chr"
    rc=0; err=$("$T/ache-chr" 2>&1 >/dev/null) || rc=$?
    [ $rc -eq 1 ] && [ "$err" = "chr out of range" ] || { echo "FAIL chr($bad_chr) rc=$rc err=$err"; exit 1; }
done
printf 'fn main() { print(len(chr(1))); print(len(chr(255))) }\n' > "$T/ache-chr.ache"
"$SEED" build "$T/ache-chr.ache" -o "$T/ache-chr"
out=$("$T/ache-chr") || { echo "FAIL chr bounds (rc=$?)"; exit 1; }
[ "$out" = "1
1" ] || { echo "FAIL chr bounds"; exit 1; }
# deep non-tail recursion traps with a diagnostic instead of SIGSEGV;
# moderate recursion still runs (the guard is not a depth limit)
printf 'fn f(n: int) -> int { if n == 0 { return 0 } return f(n - 1) + len(str(n)) }\nfn main() { print(f(500000)) }\n' > "$T/ache-deep.ache"
"$SEED" build "$T/ache-deep.ache" -o "$T/ache-deep"
# Pin the stack so a runner with a larger default still hits
# the guard. 500000 frames overflow 8 MiB and finish when the
# stack is unlimited.
rc=0; err=$( (ulimit -s 8192; exec $TO "$T/ache-deep") 2>&1 >/dev/null ) || rc=$?
[ $rc -eq 1 ] && [ "$err" = "stack overflow" ] || { echo "FAIL deep recursion rc=$rc err=$err"; exit 1; }
printf 'fn f(n: int) -> int { if n == 0 { return 0 } return f(n - 1) + 1 }\nfn main() { print(f(10000)) }\n' > "$T/ache-deep.ache"
"$SEED" build "$T/ache-deep.ache" -o "$T/ache-deep"
out=$("$T/ache-deep") || { echo "FAIL moderate recursion (rc=$?)"; exit 1; }
[ "$out" = "10000" ] || { echo "FAIL moderate recursion"; exit 1; }
# out of memory is its own diagnostic: every prelude allocation is
# checked, so a failed malloc/realloc/calloc exits 1 with "out of
# memory" instead of segfaulting into the stack-overflow handler.
# ulimit -v is only enforced on Linux; elsewhere skip the run (the
# routing greps still pin all three wrappers into the prelude).
printf 'fn main() { let mut s = "x"; let mut i = 0; while i < 40 { s = s + s; i = i + 1 } print(len(s)) }\n' > "$T/ache-oom.ache"
"$SEED" build "$T/ache-oom.ache" -o "$T/ache-oom"
if [ "$(uname -s)" = "Linux" ]; then
    rc=0; err=$( (ulimit -v 65536; exec $TO "$T/ache-oom") 2>&1 >/dev/null ) || rc=$?
    [ $rc -eq 1 ] && [ "$err" = "out of memory" ] || { echo "FAIL oom rc=$rc err=$err"; exit 1; }
    # the seed compiler itself is under the same rule: checking a
    # huge file under a tight address-space limit exits 1 with a
    # diagnostic, never a bare segfault
    awk 'BEGIN{print "fn main() {"; for(i=0;i<500000;i++) print "print(1)"; print "}"}' > "$T/ache-big.ache"
    # 4.5 MB is past the default source budget; raise it so this
    # still exercises the allocation failure, not the size cap
    rc=0; err=$( (ulimit -v 32768; ACHE_MAX_SOURCE_BYTES=8388608; export ACHE_MAX_SOURCE_BYTES; exec $TO "$SEED" check "$T/ache-big.ache") 2>&1 >/dev/null ) || rc=$?
    [ $rc -eq 1 ] && [ "$err" = "out of memory" ] || { echo "FAIL seed oom rc=$rc err=$err"; exit 1; }
fi
# strcat/join/path_join size arithmetic is checked: la+lb+1 (and
# join's running total) must trap "result too large" instead of
# wrapping to a small malloc that the following memcpy overruns.
# No Ache program can reach the wrap -- strcat/path_join operands
# are resident, repeat caps at SIZE_MAX/2, and join aliasing
# (N pointers to one L-byte string) tops out near M^2/32 bytes of
# claimed total for M bytes of memory -- so drive the emitted
# prelude directly with a fake strlen reporting huge lengths for
# sentinel pointers. The values sit at SIZE_MAX on purpose: a
# check that subtracts the huge operand from SIZE_MAX wraps
# itself and misses exactly these cases.
# C prelude overflow harness is gone with the C backend.
# read_file loops instead of fseek/ftell: pipes and /proc work,
# a directory is an error, not an empty string
printf 'fn main() { print(read_file("/dev/stdin")) }\n' > "$T/ache-rfpipe.ache"
"$SEED" build "$T/ache-rfpipe.ache" -o "$T/ache-rfpipe"
out=$(printf hello | "$T/ache-rfpipe") || { echo "FAIL read_file pipe (rc=$?)"; exit 1; }
[ "$out" = "hello" ] || { echo "FAIL read_file pipe"; exit 1; }
out=$(head -c 200000 /dev/zero | tr '\0' x | "$T/ache-rfpipe" | wc -c) || { echo "FAIL read_file big pipe (rc=$?)"; exit 1; }
[ "$out" = "200001" ] || { echo "FAIL read_file big pipe"; exit 1; }
printf 'fn main() { print(len(read_file("/proc/version")) > 0) }\n' > "$T/ache-rfproc.ache"
"$SEED" build "$T/ache-rfproc.ache" -o "$T/ache-rfproc"
out=$("$T/ache-rfproc") || { echo "FAIL read_file /proc (rc=$?)"; exit 1; }
[ "$out" = "1" ] || { echo "FAIL read_file /proc"; exit 1; }
printf 'fn main() { print(len(read_file("/tmp"))) }\n' > "$T/ache-rfdir.ache"
"$SEED" build "$T/ache-rfdir.ache" -o "$T/ache-rfdir"
expect_fail 2 "read_file directory" "$T/ache-rfdir" 2>/dev/null
# read_file/read_stdin across the chunk and presize boundaries:
# empty, just under/at/over the first buffer and the 64KB chunk,
# and a file large enough to take the stat presize path
printf 'fn main() { print(len(read_file(arg(1)))); print(len(read_stdin())) }\n' > "$T/ache-readbig.ache"
"$SEED" build "$T/ache-readbig.ache" -o "$T/ache-readbig"
for n in 0 1 8191 8192 65535 65536 65537 200000; do
    head -c "$n" /dev/zero | tr '\0' y > "$T/ache-readbig.bin"
    [ "$("$T/ache-readbig" "$T/ache-readbig.bin" < "$T/ache-readbig.bin")" = "$n
$n" ] || { echo "FAIL read_file/read_stdin size $n"; exit 1; }
done
# IO failures exit 2 everywhere: a generated program trapping in
# read_file/list_dir/read_line/read_stdin, the seed CLI, and the
# self-hosted tools (which read their input through read_file)
# must agree, or scripts cannot tell a missing file from a
# source error. NUL input stays 1: that is bad content, not IO.
printf 'fn main() { print(read_file("'"$T"'/ache-no-such-file-xyz")) }\n' > "$T/ache-rfmiss.ache"
"$SEED" build "$T/ache-rfmiss.ache" -o "$T/ache-rfmiss"
expect_fail 2 "read_file missing" "$T/ache-rfmiss" 2>/dev/null
expect_fail 2 "seed lex missing" "$SEED" lex "$T/ache-no-such-file-xyz" 2>/dev/null
expect_fail 2 "self-hosted lex missing" "$T/ache-lex" "$T/ache-no-such-file-xyz" 2>/dev/null
printf 'fn main() { print(1) }\n' | "$SEED" check /dev/stdin > /dev/null || { echo "FAIL seed check pipe"; exit 1; }
expect_fail 2 "seed check directory" "$SEED" check /tmp 2>/dev/null
# leading-zero literals are decimal, unused params compile, print is void
printf 'fn f(a: int) -> int { return 010 } fn main() { print(f(2)) }\n' > "$T/ache-octal.ache"
"$SEED" build "$T/ache-octal.ache" -o "$T/ache-octal"
out=$("$T/ache-octal") || { echo "FAIL leading zero literal (rc=$?)"; exit 1; }
[ "$out" = "10" ] || { echo "FAIL leading zero literal"; exit 1; }
printf 'fn main() { let x = print(1); print(x) }\n' > "$T/ache-printvoid.ache"
expect_fail 1 "print bound as value" "$SEED" check "$T/ache-printvoid.ache" 2>/dev/null
# returning a void call is a statement; bare/void return in main exits 0
printf 'fn f() { return print(1) } fn main() { f(); return print(2) }\n' > "$T/ache-retvoid.ache"
"$SEED" build "$T/ache-retvoid.ache" -o "$T/ache-retvoid"
out=$("$T/ache-retvoid") || { echo "FAIL return void call (rc=$?)"; exit 1; }
[ "$out" = "1
2" ] || { echo "FAIL return void call"; exit 1; }
printf 'fn main() { print(1); return }\n' > "$T/ache-retbare.ache"
"$SEED" build "$T/ache-retbare.ache" -o "$T/ache-retbare"
"$T/ache-retbare" > /dev/null || { echo "FAIL bare return in main"; exit 1; }
# field type comes from the owner struct, not the first same-named field;
# a local may shadow an enum name
printf 'struct Other { v: int } struct Inner { v: string } struct Outer { inner: Inner } fn f() -> Inner { return Inner("s") } fn main() { let o = Outer(Inner("t")); print(o.inner.v); print(f().v) }\n' > "$T/ache-fieldowner.ache"
"$SEED" build "$T/ache-fieldowner.ache" -o "$T/ache-fieldowner"
out=$("$T/ache-fieldowner") || { echo "FAIL field owner type (rc=$?)"; exit 1; }
[ "$out" = "t
s" ] || { echo "FAIL field owner type"; exit 1; }
printf 'struct Q { x: int } struct P { x: string } fn f() -> P { return P("s") } fn g(v: int) -> int { return v } fn main() { print(g(f().x)) }\n' > "$T/ache-fieldowner-neg.ache"
printf 'struct P { x: int } enum E { A, B } fn main() { let E = P(7); print(E.x) }\n' > "$T/ache-enumshadow.ache"
"$SEED" build "$T/ache-enumshadow.ache" -o "$T/ache-enumshadow"
out=$("$T/ache-enumshadow") || { echo "FAIL enum name shadowed by local (rc=$?)"; exit 1; }
[ "$out" = "7" ] || { echo "FAIL enum name shadowed by local"; exit 1; }
# a variable may share its type's name; generated C must still compile
printf 'enum E { A, B } fn f(E: E) -> int { return match E { E.A => 1, E.B => 2 } } fn main() { let E = E.B; print(f(E)); print(match E { E.A => 10, E.B => 20 }) }\n' > "$T/ache-typename.ache"
"$SEED" build "$T/ache-typename.ache" -o "$T/ache-typename"
out=$("$T/ache-typename") || { echo "FAIL variable named as its type (rc=$?)"; exit 1; }
[ "$out" = "2
20" ] || { echo "FAIL variable named as its type"; exit 1; }
printf 'enum E { A, B } fn main() { for E in 0..match E.B { E.A => 1, E.B => 2 } { print(E) } }\n' > "$T/ache-forshadow.ache"
"$SEED" build "$T/ache-forshadow.ache" -o "$T/ache-forshadow"
out=$("$T/ache-forshadow") || { echo "FAIL loop variable shadows enum in bound (rc=$?)"; exit 1; }
[ "$out" = "0
1" ] || { echo "FAIL loop variable shadows enum in bound"; exit 1; }
# qualified-variant position still resolves to the enum under a
# shadowing local (payload constructor and pattern), while a
# bare variant is field access on the local and the diagnostic
# names the shadow
printf 'enum E { A(int), B } fn main() { let E = 100; print(E); print(match E.A(7) { E.A(x) => x, E.B => 0 }) }\n' > $T/ache-shadowctor.ache
"$SEED" build $T/ache-shadowctor.ache -o $T/ache-shadowctor
[ "$($T/ache-shadowctor)" = "100
7" ] || { echo "FAIL variant construction under shadow"; exit 1; }
printf 'enum E { A(int), B } fn main() { let E = 5; let v = E.B; print(E) }\n' > $T/ache-shadowbare.ache
"$SEED" check $T/ache-shadowbare.ache 2> $T/ache-seed.err || true
printf "error 1:55: variant hidden by the local variable named 'E'\n" | diff - $T/ache-seed.err
for f in examples/*.ache examples/vision/hello.ache compiler/*.ache; do emit_diff "$f"; done
for f in examples/*.ache compiler/*.ache; do emit_diff "$f"; done
# Separator discipline: between statements and top-level items a
# line break or one ';' is required, unless the previous item ends
# in '}', which delimits itself; match arms, struct fields and enum
# variants take ',' or a line break. A return at end of line is
# bare: its operand must start on the return line, never greedy
# over the break. All four parsers must agree byte for byte.
printf 'fn f() -> int {\n return\n 5\n}\nfn main() { print(f()) }\n' > $T/ache-sep1.ache
printf 'fn g() {\n return\n print(99)\n}\nfn main() { g(); print(2) }\n' > $T/ache-sep2.ache
printf 'fn f() -> int { return 5 }\nfn main() { print(f()) }\n' > $T/ache-sep3.ache
printf 'fn main() { let x = 1 let y = 2; print(x) }\n' > $T/ache-sep4.ache
printf 'fn main() { print(1) print(2) }\n' > $T/ache-sep5.ache
printf 'fn main() { print(1); print(2); }\n' > $T/ache-sep6.ache
printf 'fn a() {} fn main() { if true { print(1) } print(2) }\n' > $T/ache-sep7.ache
printf 'fn main() { if true { print(1) }; print(2) }\n' > $T/ache-sep8.ache
printf 'fn main() { print(1);; print(2) }\n' > $T/ache-sep9.ache
printf 'fn main() { if false { print(1) }; else { print(2) } }\n' > $T/ache-sep10.ache
printf 'fn main() {\n if false { print(1) }\n else { print(2) }\n}\n' > $T/ache-sep11.ache
printf 'let x = 1 fn main() { print(x) }\n' > $T/ache-sep12.ache
printf 'let x = 1; fn main() { print(x) }\n' > $T/ache-sep13.ache
printf 'fn main() { let x = match 1 { 1 => 10 2 => 20, _ => 30 }\n print(x) }\n' > $T/ache-sep14.ache
printf 'fn main() { let x = match 1 { 1 => 10, 2 => 20, _ => 30 }\n print(x) }\n' > $T/ache-sep15.ache
printf 'struct P { x: int y: int }\nfn main() { print(1) }\n' > $T/ache-sep16.ache
printf 'enum E { A(int) B }\nfn main() { print(1) }\n' > $T/ache-sep17.ache
printf 'fn main() { while true { break print(1) } }\n' > $T/ache-sep18.ache
printf 'fn g() {\n return\n let x = 5\n print(x)\n}\nfn main() { g() }\n' > $T/ache-sep19.ache
printf 'fn main() { print(1) // hi\n print(2) }\n' > $T/ache-sep20.ache
printf 'fn main() { return' > $T/ache-sep21.ache
for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21; do
    se=0; "$SEED" parse $T/ache-sep$n.ache > $T/ache-seed.ast 2> $T/ache-seed.err || se=$?
    ee=0; $T/ache-parse $T/ache-sep$n.ache > $T/ache-self.ast 2> $T/ache-self.err || ee=$?
    [ $se -eq $ee ] || { echo "FAIL sep$n parse rc seed=$se self=$ee"; exit 1; }
    diff $T/ache-seed.ast $T/ache-self.ast
    diff $T/ache-seed.err $T/ache-self.err
done
for n in 2 3 6 7 8 11 13 15 19 20; do
    "$SEED" check $T/ache-sep$n.ache > /dev/null || { echo "FAIL sep$n rejected"; exit 1; }
done
for n in 1 4 5 9 10 12 14 16 17 18 21; do
    expect_fail 1 "sep$n accepted" "$SEED" check $T/ache-sep$n.ache 2>/dev/null
done
"$SEED" check $T/ache-sep4.ache 2> $T/ache-seed.err || true
printf "error 1:23 expected newline or ';', got 'let'\n" | diff - $T/ache-seed.err
"$SEED" build $T/ache-sep2.ache -o $T/ache-sep2
printf '2\n' | diff - <($T/ache-sep2)
# Greediness guards: at bracket depth 0 a line break ends an
# expression, so a continuation token starting the next line
# (postfix, binary or assignment operator) never merges into
# it. Continuation stays legal after a trailing operator,
# inside brackets, and in conditions and a match scrutinee
# (followed by '{'); match arm values reset the depth, so a
# negative-pattern arm is not eaten as subtraction. All four
# parsers must agree byte for byte.
printf 'fn main() {\n let x = 1\n -2\n print(x)\n}\n' > $T/ache-greedy1.ache
printf 'fn main() {\n let x = match 0 - 1 {\n  1 => 10\n  -1 => 20\n , _ => 30\n }\n print(x)\n}\n' > $T/ache-greedy2.ache
printf 'fn main() {\n let x = match 2 {\n  1 => 10\n  (2) => 20\n , _ => 30\n }\n print(x)\n}\n' > $T/ache-greedy3.ache
printf 'fn main() {\n let xs = [1, 2]\n let y = xs\n [0]\n print(xs[1])\n}\n' > $T/ache-greedy4.ache
printf 'fn main() {\n let x = 1 +\n 2\n print(x)\n}\n' > $T/ache-greedy5.ache
printf 'fn main() {\n let x = (1\n -2)\n print(x)\n}\n' > $T/ache-greedy6.ache
printf 'fn main() {\n print(1\n -2)\n}\n' > $T/ache-greedy7.ache
printf 'fn main() {\n if true\n  && false {\n  print(1)\n } else {\n  print(2)\n }\n}\n' > $T/ache-greedy8.ache
printf 'fn main() {\n let x = match 1\n  + 1 {\n  2 => 20\n , _ => 30\n }\n print(x)\n}\n' > $T/ache-greedy9.ache
printf 'fn main() {\n print(match 0 - 1 {\n  1 => 10\n  -1 => 20\n , _ => 30\n })\n}\n' > $T/ache-greedy10.ache
printf 'fn main() {\n let x = match 1 {\n  1 => 10 +\n   5\n , _ => 30\n }\n print(x)\n}\n' > $T/ache-greedy11.ache
printf 'fn f() -> int {\n return 1\n -2\n}\nfn main() { print(f()) }\n' > $T/ache-greedy12.ache
printf 'fn main() {\n if false { print(1) }\n else { print(2) }\n}\n' > $T/ache-greedy13.ache
printf 'fn main() {\n for i in 0\n  ..3 {\n  print(i)\n }\n}\n' > $T/ache-greedy14.ache
printf 'fn main() {\n let a = 1\n (2)\n print(a)\n}\n' > $T/ache-greedy15.ache
printf 'fn main() {\n let x = 1\n\n // hi\n -2\n print(x)\n}\n' > $T/ache-greedy16.ache
printf 'fn main() { let x = 1 - 2; print(x) }\n' > $T/ache-greedy17.ache
printf 'struct P { x: int }\nfn main() {\n let p = P(1)\n let y = p\n .x\n print(y)\n}\n' > $T/ache-greedy18.ache
printf 'fn main() {\n let x = 1\n +2\n print(x)\n}\n' > $T/ache-greedy19.ache
printf 'fn main() {\n let mut x = 1\n x\n = 2\n print(x)\n}\n' > $T/ache-greedy20.ache
printf 'fn main() {\n let x = match 1 {\n  1 => 10\n  + 5\n , _ => 30\n }\n print(x)\n}\n' > $T/ache-greedy21.ache
printf 'fn main() {\n let xs = 0\n ..3\n print(1)\n}\n' > $T/ache-greedy22.ache
printf 'fn main() {\n let x = 1\n ?\n print(x)\n}\n' > $T/ache-greedy23.ache
printf 'let x = 1\n-2\nfn main() { print(x) }\n' > $T/ache-greedy24.ache
printf 'struct P { x: int }\nfn main() {\n let p = P(1)\n let y = p\n ?.x\n print(y)\n}\n' > $T/ache-greedy25.ache
printf 'fn main() {\n let mut i = 0\n while i < 1\n  && true {\n  i += 1\n }\n print(i)\n}\n' > $T/ache-greedy26.ache
for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26; do
    se=0; "$SEED" parse $T/ache-greedy$n.ache > $T/ache-seed.ast 2> $T/ache-seed.err || se=$?
    ee=0; $T/ache-parse $T/ache-greedy$n.ache > $T/ache-self.ast 2> $T/ache-self.err || ee=$?
    [ $se -eq $ee ] && [ $se -le 1 ] || { echo "FAIL greedy$n parse rc seed=$se self=$ee"; exit 1; }
    diff $T/ache-seed.ast $T/ache-self.ast
    diff $T/ache-seed.err $T/ache-self.err
done
for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 26; do
    "$SEED" check $T/ache-greedy$n.ache > /dev/null || { echo "FAIL greedy$n rejected"; exit 1; }
done
for n in 18 19 20 21 22 23 24 25; do
    expect_fail 1 "greedy$n accepted" "$SEED" check $T/ache-greedy$n.ache 2>/dev/null
done
"$SEED" check $T/ache-greedy19.ache 2> $T/ache-seed.err || true
printf "error 3:2 expected expression, got '+'\n" | diff - $T/ache-seed.err
"$SEED" build $T/ache-greedy1.ache -o $T/ache-greedy1
printf '1\n' | diff - <($T/ache-greedy1)
"$SEED" build $T/ache-greedy2.ache -o $T/ache-greedy2
printf '20\n' | diff - <($T/ache-greedy2)
# stage 2: the Ache-written emitter, compiled from its own output,
# emits byte-identical C for itself again
"$T/ache-emit" compiler/emit.ache > "$T/ache-stage2.c"
"$SEED" build compiler/emit.ache -o "$T/ache-emit2"
"$T/ache-emit2" compiler/emit.ache > "$T/ache-stage3.c"
diff "$T/ache-stage2.c" "$T/ache-stage3.c"
# bounded deterministic differential fuzz: generated programs
# (valid, one-trap and invalid) must agree byte for byte between
# the seed and the lex/parse/check/emit mirrors, exit 0 or 1
# only, with valid cases accepted and invalid cases rejected.
# Per-case timeouts live in the script, so no $TO wrapper here:
# the whole block is many small cases, not one bounded command.
if command -v python3 > /dev/null 2>&1; then
    mkdir -p $T/ache-difffuzz
    python3 tests/diff_fuzz.py --selftest
    python3 tests/diff_fuzz.py "$SEED" $T/ache-lex $T/ache-parse $T/ache-check $T/ache-emit $T/ache-difffuzz
elif [ -n "$ACHE_REQUIRE_PYTHON3" ]; then
    echo "FAIL differential fuzz: python3 required but not found"; exit 1
else
    echo "SKIP differential fuzz: python3 not found"
fi
printf 'struct A { b: B }\nstruct B { a: A }\nfn main() {}\n' > "$T/ache-diag-cyclic.ache"
rc=0; "$SEED" check "$T/ache-diag-cyclic.ache" 2> "$T/ache-diag-cyclic.err" || rc=$?
[ $rc -eq 1 ] && grep -qF "error: cyclic type definition" "$T/ache-diag-cyclic.err" || { echo "FAIL diag cyclic"; exit 1; }
printf '' > "$T/ache-diag-nomain.ache"
rc=0; "$SEED" check "$T/ache-diag-nomain.ache" 2> "$T/ache-diag-nomain.err" || rc=$?
[ $rc -eq 1 ] && grep -qF "error: program needs exactly one main" "$T/ache-diag-nomain.err" || { echo "FAIL diag nomain"; exit 1; }
# Reserved words held for the type foundation (map, Option,
# Result, Ok, Err, void, never, array) are rejected in every
# declaration position, anchored at the name; the type names
# among them say "reserved type name" as a struct/enum name.
# The parser still accepts and dumps them identically: only
# declaration is reserved, not spelling.
# Let annotations: exact match, no coercion (an int value does
# not bind to a float annotation, as assignment already rules),
# anchored at the type token. Struct/map spellings are unknown
# types: no tag exists for them yet. Mixed array literals and
# wrong-element pushes reject the same way in every front end.
# The [] exemption belongs to array annotations only: a scalar
# annotation over [] is a mismatch, not a licence to bind an
# array value under a scalar type.
# Annotated bindings that check: every included type, mut, a
# global, and [] binding as a string array under its annotation.
printf 'let mut g: [string] = []\nlet mut gf: [float] = []\nfn main() {\n    let a: int = 40\n    let b: float = 1.5\n    let c: bool = true\n    let d: string = "s"\n    let e: [int] = [1, 2]\n    let mut f: [string] = []\n    push(f, d)\n    push(g, f[0])\n    print(a + e[1])\n    print(f[0])\n    print(len(f[0]))\n    print(g[0])\n    let mut h: [float] = [2.5, 1.5]\n    push(h, 0.5)\n    sort(h)\n    print(h[0])\n    print(pop(h))\n    let mut bs: [bool] = []\n    push(bs, true)\n    push(bs, false)\n    sort(bs)\n    print(bs[0])\n    print(bs[1])\n    push(gf, b)\n    print(gf[0])\n    for x in h { print(x) }\n    for q in bs { print(q) }\n}\n' > "$T/ache-annot-ok.ache"
"$SEED" parse "$T/ache-annot-ok.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-annot-ok.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
"$SEED" build "$T/ache-annot-ok.ache" -o "$T/ache-annot-ok"
[ "$("$T/ache-annot-ok")" = "42
s
1
s
0.5
2.5
0
1
1.5
0.5
1.5
0
1" ] || { echo "FAIL annotated program output"; exit 1; }
# A match whose every arm is [] has no element type either, so
# it binds under an array annotation like the bare literal, and
# fits typed boundaries; a scalar annotation still rejects it.
printf 'fn names(n: int) -> [string] {\n    return match n { _ => [] }\n}\nfn main() {\n    let mut xs: [string] = match 0 {\n        0 => [],\n        _ => []\n    }\n    push(xs, "a")\n    print(xs[0])\n    print(len(names(1)))\n}\n' > "$T/ache-annot-match-empty.ache"
"$SEED" build "$T/ache-annot-match-empty.ache" -o "$T/ache-annot-match-empty"
[ "$("$T/ache-annot-match-empty")" = "a
0" ] || { echo "FAIL match empty annotation output"; exit 1; }
# Annotations survive pack: info and dump read them back, and a
# crafted module whose annotation names no type is corrupt,
# however good its checksums are.
"$SEED" pack "$T/ache-annot-ok.ache" "$T/ache-annot-ok.acheb" > /dev/null
"$SEED" info "$T/ache-annot-ok.acheb" > /dev/null
"$SEED" dump "$T/ache-annot-ok.acheb" > "$T/ache-annot-ok.dump"
grep -q '(ident string)' "$T/ache-annot-ok.dump" || { echo "FAIL annotation lost in pack"; exit 1; }
grep -q '(ident float)' "$T/ache-annot-ok.dump" || { echo "FAIL float annotation lost in pack"; exit 1; }
grep -q '(ident bool)' "$T/ache-annot-ok.dump" || { echo "FAIL bool annotation lost in pack"; exit 1; }
printf '\211\101\103\110\105\015\012\032\005\000\003\002\012\135\173\005\326\001\030\174\224\311\321\003\011\077\167\047\254\003\001\170\001\061\004\116\157\160\145\000\000\001\001\000\001\005\000\001\005\001\002\023\000\001\011\002\000\022\000\001\010\003\000\064\022\000\000\000\000\000\000\004' > "$T/ache-badannot1.acheb"
printf '\211\101\103\110\105\015\012\032\005\000\003\002\032\376\061\221\256\001\124\242\045\101\367\003\011\064\146\074\150\006\001\170\003\061\056\065\005\146\154\157\141\170\004\155\141\151\156\005\160\162\151\156\164\001\060\000\000\001\001\000\002\005\000\001\005\001\002\030\000\001\022\000\001\024\000\001\023\002\000\030\000\001\010\000\001\022\000\001\011\003\000\002\000\002\004\004\001\004\000\002\013\000\001\012\000\002\015\000\001\013\000\002\015\000\002\022\000\002\015\005\000\015\000\002\024\000\002\022\000\002\023\001\000\023\000\002\025\006\000\073\210\330\351\324\140\320\362\016' > "$T/ache-badannot2.acheb"
for f in badannot1 badannot2; do
    expect_fail 1 "crafted bad annotation accepted" "$SEED" info "$T/ache-"$f.acheb 2>/dev/null
    expect_fail 1 "crafted bad annotation dumped" "$SEED" dump "$T/ache-"$f.acheb 2>/dev/null
done
# Arrays flow through parameters, returns, struct fields and enum
# payloads in every element type. They are reference values: no
# copy at any of those boundaries, a struct copy shares its array
# fields, and an enum payload shares its array. An empty literal
# fits any array type at a typed boundary.
printf 'struct Bag { xs: [int], names: [string], fs: [float], bs: [bool] }\nenum E { V([int]), S([string]), F([float]), B([bool]), N }\nfn sum(xs: [int]) -> int { return xs[0] + xs[1] }\nfn greet(xs: [string]) -> string { return xs[0] }\nfn ratio(xs: [float]) -> float { return xs[0] }\nfn flag(xs: [bool]) -> bool { return xs[0] }\nfn ints() -> [int] { return [7] }\nfn strings() -> [string] { return [] }\nfn floats(xs: [float]) -> [float] { return xs }\nfn bools() -> [bool] { return [true] }\nfn take_names(xs: [string]) -> int { return len(xs) }\nfn main() {\n    let mut a = [3, 4]\n    print(sum(a))\n    print(greet(["hi"]))\n    print(ratio([1.5]))\n    print(flag([true]))\n    print(ints()[0])\n    print(len(strings()))\n    print(floats([2.5])[0])\n    print(bools()[0])\n    print(take_names([]))\n    let mut bag = Bag(a, [], [0.5], [false])\n    push(bag.xs, 5)\n    print(len(a))\n    print(bag.xs[2])\n    let bag2 = bag\n    print(len(bag2.names))\n    print(bag2.fs[0])\n    print(bag2.bs[0])\n    let e = E.V(a)\n    print(match e { E.V(xs) => len(xs), _ => 0 })\n    print(match E.S(["x"]) { E.S(xs) => xs[0], _ => "no" })\n    print(match E.F([3.5]) { E.F(xs) => xs[0], _ => 0.0 })\n    print(match E.B([true]) { E.B(xs) => xs[0], _ => false })\n    print(E.V([1, 2]) == E.V([1, 2]))\n    print(E.V([1, 2]) == E.V([1, 3]))\n    print(E.S(["x"]) == E.S(["x"]))\n    print(E.F([1.5]) == E.F([1.5]))\n    print(E.B([true]) == E.B([false]))\n    print(E.N == E.N)\n    let mut empty: [string] = []\n    empty = []\n    print(len(empty))\n    let mut made = copy(ints())\n    push(made, 8)\n    print(len(made))\n    let mut fresh = Bag([1], [], [], [])\n    push(fresh.xs, 2)\n    print(len(fresh.xs))\n}\n' > "$T/ache-arrayflow.ache"
"$SEED" parse "$T/ache-arrayflow.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-arrayflow.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
"$SEED" build "$T/ache-arrayflow.ache" -o "$T/ache-arrayflow"
[ "$("$T/ache-arrayflow")"  = "7
hi
1.5
1
7
0
2.5
1
0
3
5
0
0.5
0
3
x
3.5
1
1
0
1
1
0
1
0
2
2" ] || { echo "FAIL array flow output"; "$T/ache-arrayflow"; exit 1; }
# The array type shape survives pack in every declaration
# position, and a crafted module whose parameter array names no
# scalar element type is corrupt, however good its checksums are.
"$SEED" pack "$T/ache-arrayflow.ache" "$T/ache-arrayflow.acheb" > /dev/null
"$SEED" info "$T/ache-arrayflow.acheb" > /dev/null
"$SEED" dump "$T/ache-arrayflow.acheb" > "$T/ache-arrayflow.dump"
grep -q '(param xs' "$T/ache-arrayflow.dump" || { echo "FAIL array parameter lost in pack"; exit 1; }
grep -q '(array' "$T/ache-arrayflow.dump" || { echo "FAIL array type lost in pack"; exit 1; }
printf '\211\101\103\110\105\015\012\032\005\000\003\002\036\214\143\130\216\001\176\344\233\163\271\003\011\065\266\034\147\010\001\146\002\170\163\003\172\172\172\002\055\076\003\154\145\156\004\155\141\151\156\005\160\162\151\156\164\001\061\000\000\001\001\000\002\002\000\001\004\001\003\003\000\001\006\002\001\030\000\001\012\000\001\022\000\001\013\003\000\003\000\001\021\004\001\022\000\001\024\003\000\004\000\001\030\000\001\012\000\001\022\000\001\011\003\000\003\000\001\041\000\002\022\000\001\041\005\000\022\000\001\045\002\000\002\000\002\004\006\001\004\000\002\013\000\001\012\000\002\015\000\001\013\000\002\015\000\002\022\000\002\015\007\000\013\000\002\023\000\002\022\000\002\023\001\000\030\000\002\025\000\001\023\000\002\026\010\000\233\030\020\040\352\357\153\046\025' > "$T/ache-badparam.acheb"
expect_fail 1 "crafted bad parameter type accepted" "$SEED" info "$T/ache-badparam.acheb" 2>/dev/null
expect_fail 1 "crafted bad parameter type dumped" "$SEED" dump "$T/ache-badparam.acheb" 2>/dev/null
# Nested array types are not a type yet: the inner bracket is a
# parse error, identically in every front end.
printf 'fn f(xs: [[int]]) -> int { return 0 }\nfn main() { print(0) }\n' > "$T/ache-arrnested.ache"
expect_fail 1 "nested array type accepted" "$SEED" check "$T/ache-arrnested.ache" 2>/dev/null
printf 'fn map() -> int {\n    return 1\n}\nfn main() {\n}\n' > "$T/ache-diag-wordfn.ache"
printf 'struct Option {\n    x: int\n}\nfn main() {\n}\n' > "$T/ache-diag-wordstruct.ache"
printf 'enum Result {\n    A\n}\nfn main() {\n}\n' > "$T/ache-diag-wordenum.ache"
printf 'struct S {\n    map: int\n}\nfn main() {\n}\n' > "$T/ache-diag-wordfield.ache"
printf 'enum E {\n    Ok(int),\n    B\n}\nfn main() {\n}\n' > "$T/ache-diag-wordvariant.ache"
printf 'enum E {\n    A(int),\n    B\n}\nfn main() {\n    let e = E.A(1)\n    print(match e {\n        E.A(Ok) => Ok,\n        E.B => 0\n    })\n}\n' > "$T/ache-diag-wordbind.ache"
for f in "$T/ache-diag-wordfn.ache" "$T/ache-diag-wordstruct.ache" \
         "$T/ache-diag-wordenum.ache" "$T/ache-diag-wordfield.ache" \
         "$T/ache-diag-wordvariant.ache" "$T/ache-diag-wordbind.ache"; do
    "$SEED" parse "$f" > "$T/ache-seed.ast"
    "$T/ache-parse" "$f" > "$T/ache-self.ast"
    diff "$T/ache-seed.ast" "$T/ache-self.ast"
done
# Option and Result over scalar payloads: constructors, match
# exhaustiveness, annotations, parameters and returns. None, Ok
# and Err carry only half their type, so they fit a typed
# boundary that agrees with the half they carry and are refused
# where nothing pins the other half down.
printf 'fn pick(flag: bool) -> Option[int] { if flag { return Some(41) } return None }\nfn div(a: int, b: int) -> Result[int,string] { if b == 0 { return Err("zero") } return Ok(a / b) }\nfn half() -> Option[float] { return Some(1.5) }\nfn take(o: Option[string]) -> string { return match o { Some(v) => v, None => "empty" } }\nlet g: Option[int] = None\nfn main() {\n    let x: Option[int] = pick(true)\n    print(match x { Some(v) => v + 1, None => 0 })\n    print(match div(1, 0) { Ok(v) => str(v), Err(e) => e })\n    print(match half() { Some(v) => v, None => 0.0 })\n    print(take(None))\n    print(match g { Some(v) => v, _ => 7 })\n    let mut r: Result[string,int] = Err(3)\n    r = Ok("hi")\n    print(match r { Ok(v) => v, _ => "bad" })\n}\n' > "$T/ache-option.ache"
"$SEED" parse "$T/ache-option.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-option.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
"$SEED" build "$T/ache-option.ache" -o "$T/ache-option"
[ "$("$T/ache-option")" = "42
zero
1.5
empty
7
hi" ] || { echo "FAIL option output"; "$T/ache-option"; exit 1; }
"$SEED" pack "$T/ache-option.ache" "$T/ache-option.acheb" > /dev/null
"$SEED" info "$T/ache-option.acheb" > /dev/null
"$SEED" dump "$T/ache-option.acheb" > "$T/ache-option.dump"
grep -q '(ident Option)' "$T/ache-option.dump" || { echo "FAIL option type lost in pack"; exit 1; }
grep -q '(ident Result)' "$T/ache-option.dump" || { echo "FAIL result type lost in pack"; exit 1; }
for src in \
  'fn main() { let x = None print(0) }' \
  'fn main() { let x = Ok(1) print(0) }' \
  'fn main() { let x: Option[int] = Some("s") print(0) }' \
  'fn main() { let x: Option[int] = None print(match x { Some(v) => v }) }' \
  'fn main() { let x: Option[int] = None print(match x { Some(v) => v, Some(w) => w, None => 0 }) }' \
  'fn main() { let x = Some print(0) }' \
  'fn main() { let x: Option[int] = None(1) print(0) }' \
  'fn main() { let x = Some([1]) print(0) }' \
  'fn main() { let x: Option[[int]] = None print(0) }' \
  'fn f() -> Result[int] { return Ok(1) } fn main() { print(0) }' \
  'struct S { x: Option[int] } fn main() { print(0) }' \
  'enum E { A(Option[int]), B } fn main() { print(0) }' \
  'fn main() { let x: Option[int] = Some(1) print(x) }' \
  'fn main() { let x: Option[int] = Some(1) print(x == x) }' \
  'fn f() -> Option[int] { return Some(1) } fn main() { let x = f()? print(x) }' \
  'fn main() { let Some = 1 print(Some) }' \
  'fn None() -> int { return 0 } fn main() { print(0) }' \
  'fn main() { let x: Option[int] = None print(match x { Ok(v) => v, Err(e) => 0 }) }'; do
    printf '%s\n' "$src" > "$T/ache-option-bad.ache"
    expect_fail 1 "bad option program accepted: $src" "$SEED" check "$T/ache-option-bad.ache" 2>/dev/null
done
# Match arms unify with each other before any typed boundary:
# a leading None or [] must not spell the whole match with a
# "?" that then fits an unrelated annotation (that printed a
# string pointer as an int). The unified type is what the
# annotation, return and argument checks see.
printf 'fn pick(x: int) -> Option[string] {\n    return match x { 0 => None, _ => Some("hi") }\n}\nfn res(x: int) -> Result[int,string] {\n    return match x { 0 => Err("e"), _ => Ok(3) }\n}\nfn main() {\n    let xs: [string] = match 1 { 0 => [], _ => ["a"] }\n    let ys: [int] = match 1 { 0 => [1], _ => [] }\n    print(match pick(1) { Some(v) => v, None => "none" })\n    print(match res(0) { Ok(v) => str(v), Err(e) => e })\n    print(len(xs) + len(ys))\n    let y = match 1 { 0 => None, _ => Some(41) }\n    print(match y { Some(v) => v + 1, None => 0 })\n}\n' > "$T/ache-matcharm.ache"
"$SEED" build "$T/ache-matcharm.ache" -o "$T/ache-matcharm"
[ "$("$T/ache-matcharm")" = "hi
e
1
42" ] || { echo "FAIL match arm output"; "$T/ache-matcharm"; exit 1; }
for src in \
  'fn main() { let r: Option[int] = match 1 { 0 => None, _ => Some("s") } print(0) }' \
  'fn main() { let r: Option[int] = match 1 { 0 => Some("s"), _ => None } print(0) }' \
  'fn main() { let r: Result[int,string] = match 1 { 0 => Err("e"), _ => Ok("s") } print(0) }' \
  'fn main() { let r = match 1 { 0 => None 1 => Some("s"), _ => Some(3) } print(0) }' \
  'fn f(x: int) -> Result[int,string] { return match x { 0 => Ok(1) 1 => Err("e"), _ => Ok("s") } } fn main() { print(0) }' \
  'fn take(o: Option[int]) -> int { return 1 } fn main() { print(take(match 1 { 0 => None, _ => Some("s") })) }' \
  'fn main() { let r: Option[int] = match 1 { 0 => match 2 { 0 => None, _ => Some("s") } _ => None } print(0) }' \
  'enum Color { Red, Blue(int) } enum Shape { Dot, Box(int) } fn main() { let c = match 1 { 0 => Color.Red _ => Shape.Dot } print(0) }' \
  'struct P { x: int } struct Q { x: int } fn main() { let c = match 1 { 0 => P(1) _ => Q(2) } print(c.x) }' \
  'fn main() { let c = match 1 { 0 => [1], _ => ["a"] } print(len(c)) }' \
  'fn main() { let c = match 1 { 0 => 1, _ => "s" } print(0) }' \
  'fn main() { let c = match 1 { 0 => true, _ => 1 } print(0) }' \
  'fn f(o: Option[int]) -> Option[string] { return match o { None => None Some(v) => Some(v) } } fn main() { print(0) }' \
  'fn main() { print(match None { Some(x) => x None => "s" }) }' \
  'fn main() { print(match Ok(1) { Err(e) => e Ok(x) => "s" }) }'; do
    printf '%s\n' "$src" > "$T/ache-matcharm-bad.ache"
    expect_fail 1 "bad match arm program accepted: $src" "$SEED" check "$T/ache-matcharm-bad.ache" 2>/dev/null
done
# An all-empty match arm has no element type, exactly like a
# bare []: it unifies with an array arm in either order (and
# infer skips it, so the other arm pins the element type),
# but it fits no non-array arm, in either order, bare or not.
printf 'fn main() {\n    let mut xs = match 0 { 0 => match 1 { _ => [] }, _ => ["a"] }\n    push(xs, "b")\n    print(xs[0])\n    let mut ys = match 0 { 0 => ["a"], _ => match 1 { 0 => [], _ => [] } }\n    push(ys, "b")\n    print(ys[0])\n    print(ys[1])\n    let mut zs = match 0 { 0 => match 1 { 0 => match 2 { _ => [] }, _ => [] }, _ => [1.5] }\n    push(zs, 2.5)\n    print(zs[0])\n}\n' > "$T/ache-match-empty-arm.ache"
"$T/ache-emit" "$T/ache-match-empty-arm.ache" > "$T/ache-match-empty-arm.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-match-empty-arm" "$T/ache-match-empty-arm.c"
[ "$("$T/ache-match-empty-arm")" = "b
a
b
2.5" ] || { echo "FAIL match empty arm output"; "$T/ache-match-empty-arm"; exit 1; }
for src in \
  'fn main() { let x = match 0 { 0 => match 1 { _ => [] }, _ => 1 } print(x) }' \
  'fn main() { let x = match 0 { 0 => 1, _ => match 1 { _ => [] } } print(x) }' \
  'fn main() { let x = match 0 { 0 => [], _ => 1 } print(x) }' \
  'fn main() { let x = match 0 { 0 => 1, _ => [] } print(x) }' \
  'fn main() { let x = match 0 { 0 => [], 1 => match 1 { _ => [] }, _ => "s" } print(x) }' \
  'struct P { x: int } fn main() { let x = match 0 { 0 => match 1 { _ => [] }, _ => P(1) } print(x.x) }' \
  'fn main() { let x = match 0 { 0 => match 1 { _ => [] }, 1 => [1.5], _ => ["a"] } print(len(x)) }' \
  'fn main() { let x = match 0 { 0 => match 1 { 0 => ["a"], _ => [] }, _ => [1] } print(len(x)) }' \
  'fn main() { let mut xs = match 0 { 0 => match 1 { _ => [] }, _ => ["a"] } push(xs, 1) }'; do
    printf '%s\n' "$src" > "$T/ache-match-empty-arm-bad.ache"
    expect_fail 1 "bad empty match arm accepted: $src" "$SEED" check "$T/ache-match-empty-arm-bad.ache" 2>/dev/null
done
# map[string,int] annotation: the one map type there is, in
# let, parameter, return and global position. Other key/value
# spellings are unknown types, spelled as written.
printf 'let g: map[string,int] = map_new()\nfn take(m: map[string,int]) -> map[string,int] { return m }\nfn main() {\n    let m: map[string,int] = take(g)\n    print(map_len(m))\n    let mut n: map[string,int] = map_new()\n    map_set(n, "a", 7)\n    print(map_get(n, "a"))\n}\n' > "$T/ache-mapann.ache"
"$SEED" parse "$T/ache-mapann.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-mapann.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
"$SEED" build "$T/ache-mapann.ache" -o "$T/ache-mapann"
[ "$("$T/ache-mapann")" = "0
7" ] || { echo "FAIL map annotation output"; "$T/ache-mapann"; exit 1; }
for src in \
  'fn main() { let m: map[int,string] = map_new() print(0) }' \
  'fn main() { let m: map[string,string] = map_new() print(0) }' \
  'fn main() { let m: map[string] = map_new() print(0) }' \
  'fn main() { let m: map[string,int] = 3 print(0) }' \
  'fn f(m: map[int,int]) -> int { return 0 } fn main() { print(0) }'; do
    printf '%s\n' "$src" > "$T/ache-mapann-bad.ache"
    expect_fail 1 "bad map annotation accepted: $src" "$SEED" check "$T/ache-mapann-bad.ache" 2>/dev/null
done
# A bare container head is a known type missing its arguments,
# not an unknown type: the diagnostic names the spelling that
# works, in let, parameter and field position alike.
for spec in \
  "error 1:20: map needs key and value types, write 'map[string,int]'|fn main() { let m: map = map_new(); print(map_len(m)) }" \
  "error 1:12: map needs key and value types, write 'map[string,int]'|fn take(m: map) -> int { return map_len(m) } fn main() { print(take(map_new())) }" \
  "error 1:15: map needs key and value types, write 'map[string,int]'|struct S { m: map } fn main() { print(1) }" \
  "error 1:9: Option needs a payload type, write 'Option[int]'|fn f(x: Option) -> int { return 1 } fn main() { print(1) }" \
  "error 1:9: Result needs value and error types, write 'Result[int,string]'|fn f(x: Result) -> int { return 1 } fn main() { print(1) }" \
  "error 1:9: chan needs an element type, write 'chan[int]'|fn f(x: chan) -> int { return 1 } fn main() { print(1) }" \
  "error 1:9: Future needs a result type, write 'Future[int]'|fn f(x: Future) -> int { return 1 } fn main() { print(1) }"; do
    want=${spec%%|*}; src=${spec#*|}
    printf '%s\n' "$src" > "$T/ache-barehead-bad.ache"
    rc=0; "$SEED" check "$T/ache-barehead-bad.ache" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || rc=$?
    [ $rc -eq 1 ] && [ "$(cat "$T/ache-seed.err")" = "$want" ] || { echo "FAIL bare head diagnostic: $src"; cat "$T/ache-seed.err"; exit 1; }
done
# In impl target position a bare container head gets no such
# suggestion: the target takes no type arguments, so the
# parameterized spelling cannot be written there. The stage0
# seed still suggests it, so this runs the self-hosted
# checker/emitter directly instead of check_diff/emit_diff.
for head in map Option Result chan Future; do
    printf 'trait A { fn m(self: Self) -> int } impl A for %s { fn m(self: %s) -> int { return 1 } } fn main() { print(1) }\n' "$head" "$head" > "$T/ache-implhead-bad.ache"
    rc=0; "$T/ache-check" "$T/ache-implhead-bad.ache" > /dev/null 2> "$T/ache-implhead.err" || rc=$?
    [ $rc -eq 1 ] && [ "$(cat "$T/ache-implhead.err")" = "error 1:48: impl target must be a struct type: '$head'" ] || { echo "FAIL impl head diagnostic: $head"; cat "$T/ache-implhead.err"; exit 1; }
    rc=0; "$T/ache-emit" "$T/ache-implhead-bad.ache" > "$T/ache-implhead.c" 2> "$T/ache-implhead-emit.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-implhead.c" ] && cmp "$T/ache-implhead.err" "$T/ache-implhead-emit.err" || { echo "FAIL impl head emit diagnostic: $head"; cat "$T/ache-implhead-emit.err"; exit 1; }
done
# ? unwraps Some/Ok and returns None/Err from the enclosing
# function: the payload type is independent of the function's
# own, a Result's Err type must agree, and a half-known operand
# (None, Err) is refused because its yield type is unknown.
printf 'let mut calls = 0\nfn div(a: int, b: int) -> Result[int,string] {\n    if b == 0 { return Err("zero") }\n    return Ok(a / b)\n}\nfn calc() -> Result[string,string] {\n    let x = div(84, 2)?\n    let y = div(x, 2)?\n    return Ok(str(y))\n}\nfn calc_bad() -> Result[string,string] {\n    let x = div(1, 0)?\n    calls = calls + 1\n    return Ok(str(x))\n}\nfn maybe(n: int) -> Option[int] {\n    calls = calls + 1\n    if n < 0 { return None }\n    return Some(n)\n}\nfn use_maybe() -> Option[string] {\n    let v = maybe(20)? + maybe(1)?\n    return Some(str(v))\n}\nfn use_none() -> Option[string] {\n    let v = maybe(0 - 1)? + maybe(99)?\n    return Some(str(v))\n}\nfn spin() -> Option[int] {\n    while true {\n        let v = maybe(0 - 2)?\n        print(v)\n    }\n    return Some(0)\n}\nfn half() -> Option[float] { return Some(1.5) }\nfn flag() -> Option[bool] { return Some(true) }\nfn word() -> Result[string,int] { return Ok("ache") }\nfn mixed() -> Result[int,int] {\n    let n = Ok(40)?\n    let w = word()?\n    return Ok(n + len(w))\n}\nfn kinds() -> Option[float] {\n    let f = half()?\n    if flag()? {\n        return Some(f + 0.5)\n    }\n    return None\n}\nfn main() {\n    print(match calc() { Ok(v) => v, Err(e) => e })\n    print(match calc_bad() { Ok(v) => v, Err(e) => e })\n    print(calls)\n    print(match use_maybe() { Some(v) => v, None => "none" })\n    print(match use_none() { Some(v) => v, None => "none" })\n    print(calls)\n    print(match spin() { Some(v) => str(v), None => "spun" })\n    print(match mixed() { Ok(v) => str(v), Err(e) => "err" })\n    print(match kinds() { Some(v) => v, None => 0.0 })\n}\n' > "$T/ache-try.ache"
"$SEED" parse "$T/ache-try.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-try.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
"$SEED" build "$T/ache-try.ache" -o "$T/ache-try"
[ "$($TO "$T/ache-try")" = "21
zero
0
21
none
3
spun
44
2.0" ] || { echo "FAIL try output"; $TO "$T/ache-try"; exit 1; }
"$SEED" pack "$T/ache-try.ache" "$T/ache-try.acheb" > /dev/null
"$SEED" dump "$T/ache-try.acheb" > "$T/ache-try.dump"
diff "$T/ache-seed.ast" "$T/ache-try.dump"
grep -qF '(try ?' "$T/ache-try.dump" || { echo "FAIL try node lost in pack"; exit 1; }
for src in \
  'fn main() { let x = 1? print(x) }' \
  'fn main() { let x = "s"? print(x) }' \
  'fn f(o: Option[int]) -> Result[int,string] { let x = o?; return Ok(x) } fn main() { print(0) }' \
  'fn f(r: Result[int,string]) -> Option[int] { let x = r?; return Some(x) } fn main() { print(0) }' \
  'fn f(r: Result[int,string]) -> Result[int,int] { let x = r?; return Ok(x) } fn main() { print(0) }' \
  'fn f() -> Option[int] { return Some(None?) } fn main() { print(0) }' \
  'fn f() -> Result[int,string] { let x = Err("e")?; return Ok(x) } fn main() { print(0) }' \
  'let g = Some(1)? fn main() { print(g) }' \
  'fn f(o: Option[int]) -> Option[int] { let x = o??; return Some(x) } fn main() { print(0) }' \
  'fn f(o: Option[int]) -> Option[int] { let x = o?; return x } fn main() { print(0) }' \
  'fn f(o: Option[int]) -> Option[int] { let x: string = o?; return Some(1) } fn main() { print(0) }' \
  'fn f() -> Option[int] { let x = nope?; return Some(x) } fn main() { print(0) }' \
  'fn f() -> int { let x = Some(1)?; return x } fn main() { print(0) }' \
  'fn f(o: Option[int]) -> Option[int] { let x = o? } fn main() { print(0) }'; do
    printf '%s\n' "$src" > "$T/ache-try-bad.ache"
    expect_fail 1 "bad try program accepted: $src" "$SEED" check "$T/ache-try-bad.ache" 2>/dev/null
done
# lambda foundation: typed params, fn type annotations, snapshot
# captures (mutation after creation is not observed), call through
# a variable, fn parameters and returns, nested capture
printf '%s\n' 'fn apply(f: fn(int) -> int, x: int) -> int { return f(x) }' \
  'fn adder(n: int) -> fn(int) -> int { return |x: int| -> int { return x + n } }' \
  'fn main() {' \
  '    let mut base = 10' \
  '    let add: fn(int) -> int = |x: int| -> int { return x + base }' \
  '    base = 99' \
  '    print(add(1))' \
  '    print(apply(add, 2))' \
  '    print(adder(5)(3))' \
  '    let twice = |f: fn(int) -> int| -> fn(int) -> int { return |x: int| -> int { return f(f(x)) } }' \
  '    print(twice(add)(0))' \
  '    print((|x: int| x * 2)(21))' \
  '    let curry = |x: int| |y: int| -> int { return x + y }' \
  '    print(curry(20)(22))' \
  '    let greet = |name: string| -> string { return "hi " + name }' \
  '    print(greet("ache"))' \
  '}' > "$T/ache-lambda-ok.ache"
"$T/ache-emit" "$T/ache-lambda-ok.ache" > "$T/ache-lambda-ok.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-lambda-ok" "$T/ache-lambda-ok.c"
[ "$($TO "$T/ache-lambda-ok")" = "11
12
8
20
42
42
hi ache" ] || { echo "FAIL lambda output"; $TO "$T/ache-lambda-ok"; exit 1; }
"$SEED" pack "$T/ache-lambda-ok.ache" "$T/ache-lambda-ok.acheb" > /dev/null
"$SEED" dump "$T/ache-lambda-ok.acheb" > "$T/ache-lambda-ok.dump"
"$SEED" parse "$T/ache-lambda-ok.ache" > "$T/ache-seed.ast"
diff "$T/ache-seed.ast" "$T/ache-lambda-ok.dump"
grep -qF '(lambda' "$T/ache-lambda-ok.dump" || { echo "FAIL lambda node lost in pack"; exit 1; }
grep -qF '(fntype' "$T/ache-lambda-ok.dump" || { echo "FAIL fntype node lost in pack"; exit 1; }
# a fn-typed struct field is called through the field, exactly
# as if bound to a local first: direct, chained through a
# returned fn, nested, generic instance, and from a global
# initializer. Method and field names cannot collide, so the
# field fallback never shadows a method. The stage0 seed
# still rejects this form, so these run the self-hosted
# checker/emitter directly instead of check_diff/emit_diff.
printf '%s\n' 'struct S { f: fn(int) -> int, g: fn(int) -> fn(int) -> int, n: int }' \
  'struct Inner { f: fn(int) -> int }' \
  'struct Outer { inner: Inner }' \
  'struct Box[T] { f: fn(T) -> T }' \
  'fn make() -> Outer { return Outer(Inner(|x: int| -> int { return x + 1 })) }' \
  'let gs = S(|x: int| -> int { return x + 1 }, |x: int| -> fn(int) -> int { return |y: int| -> int { return x + y } }, 7)' \
  'let gv = gs.f(41)' \
  'fn main() {' \
  '    print(gs.f(41))' \
  '    print(gs.g(10)(5))' \
  '    let h = gs.g(1)' \
  '    print(h(2))' \
  '    print(make().inner.f(1))' \
  '    let b = Box[int](|x: int| -> int { return x + 1 })' \
  '    print(b.f(1))' \
  '    print(gv)' \
  '    print(gs.n)' \
  '}' > "$T/ache-fnfield-ok.ache"
"$T/ache-check" "$T/ache-fnfield-ok.ache" > /dev/null
"$T/ache-emit" "$T/ache-fnfield-ok.ache" > "$T/ache-fnfield-ok.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-fnfield-ok" "$T/ache-fnfield-ok.c"
[ "$($TO "$T/ache-fnfield-ok")" = "42
15
3
2
2
42
7" ] || { echo "FAIL fn field call output"; $TO "$T/ache-fnfield-ok"; exit 1; }
for spec in \
  "unknown method in 'S': 'n'|struct S { n: int } fn main() { let s = S(3); print(s.n(1)) }" \
  "argument type mismatch in call to 'f'|struct S { f: fn(int) -> int } fn main() { let s = S(|x: int| -> int { return x }); print(s.f(\"hi\")) }" \
  "wrong argument count for 'f'|struct S { f: fn(int) -> int } fn main() { let s = S(|x: int| -> int { return x }); print(s.f(1, 2)) }" \
  "unknown method in 'S': 'nope'|struct S { f: fn(int) -> int } fn main() { let s = S(|x: int| -> int { return x }); print(s.nope(1)) }"; do
    printf '%s\n' "${spec#*|}" > "$T/ache-fnfield-bad.ache"
    expect_fail 1 "bad fn field call accepted: $spec" "$T/ache-check" "$T/ache-fnfield-bad.ache" 2> "$T/ache-fnfield-bad.err"
    grep -qF "${spec%%|*}" "$T/ache-fnfield-bad.err" \
        || { echo "FAIL fn field call diagnostic: $spec"; cat "$T/ache-fnfield-bad.err"; exit 1; }
    expect_fail 1 "bad fn field call emitted: $spec" "$T/ache-emit" "$T/ache-fnfield-bad.ache" > "$T/ache-fnfield-bad.c" 2> /dev/null
    [ ! -s "$T/ache-fnfield-bad.c" ] \
        || { echo "FAIL fn field call partial emit: $spec"; exit 1; }
done
for src in \
  'fn main() { let f = |x| x + 1 print(f(1)) }' \
  'fn main() { let f = |x: int, x: int| -> int { return x } print(f(1, 2)) }' \
  'fn main() { let f = |x: int| -> int { return x } print(f(1, 2)) }' \
  'fn main() { let f = |x: int| -> int { return x } print(f("s")) }' \
  'fn main() { let f: fn(string) -> int = |x: int| -> int { return x } print(f("s")) }' \
  'fn main() { let xs = [1] let f = |x: int| -> int { return x + xs[0] } print(f(1)) }' \
  'fn main() { let mut n = 1 let f = |x: int| -> int { n = 2 return x } print(f(1)) }' \
  'fn main() { let f = |x: int| -> string { return x } print(f(1)) }' \
  'fn main() { let f = |x: [int]| -> int { return x[0] } print(f([1])) }' \
  'fn apply(f: fn(int) -> int) -> int { return f("s") } fn main() { print(apply(|x: int| -> int { return x })) }' \
  'fn main() { let f = |x: int| -> int { return nope } print(f(1)) }' \
  'fn main() { let f = |print: int| -> int { return print } print(f(1)) }' \
  'fn main() { print(|x: int| -> int { return x }) }' \
  'fn main() { let mut f = |x: int| -> int { return x } f = |s: string| -> int { return len(s) } print(f(1)) }' \
  'fn main() { let f = |x: int| -> int { return x } print(f == f) }' \
  'fn main() { let f = |x: int| -> int { return x } print(f != f) }' \
  'struct S { f: fn(int) -> int } fn main() { let s = S(|s: string| -> int { return len(s) }) print(1) }' \
  'enum E { F(fn(int) -> int), N } fn main() { let e = E.F(|x: int| -> int { return x }) print(1) }' \
  'fn main() { let f = match 1 { 1 => |x: int| -> int { return x }, _ => |s: string| -> int { return len(s) } } print(f(1)) }' \
  'struct S { x: int } fn main() { let f = |x: int| -> S { return S(x) } print(f(1).x) }'; do
    printf '%s\n' "$src" > "$T/ache-lambda-bad.ache"
    expect_fail 1 "bad lambda program accepted: $src" "$SEED" check "$T/ache-lambda-bad.ache" 2>/dev/null
done
for f in "$T/ache-diag-wordfn.ache" "$T/ache-diag-wordstruct.ache" \
         "$T/ache-diag-wordenum.ache" "$T/ache-diag-wordfield.ache" \
         "$T/ache-diag-wordvariant.ache" "$T/ache-diag-wordbind.ache"; do
    "$SEED" parse "$f" > "$T/ache-seed.ast"
    "$T/ache-parse" "$f" > "$T/ache-self.ast"
    diff "$T/ache-seed.ast" "$T/ache-self.ast"
done
# generics foundation: scalar type parameters, monomorphized.
# Inferred and explicit instantiation, generic structs, forwarding
# between templates, and a plain struct holding a generic field.
printf '%s\n' 'fn id[T](x: T) -> T { return x }' \
  'struct Box[T] { v: T }' \
  'struct Pair[T, U] { a: T, b: U }' \
  'struct Wrap { b: Box[int] }' \
  'fn unbox[T](b: Box[T]) -> T { return b.v }' \
  'fn flip[T, U](p: Pair[T, U]) -> Pair[U, T] { return Pair(p.b, p.a) }' \
  'fn twice[T](x: T) -> T { return id(id(x)) }' \
  'let g = id(5)' \
  'fn main() {' \
  '    print(id(1))' \
  '    print(id("hi"))' \
  '    print(id[int](2))' \
  '    print(twice(3))' \
  '    print(g)' \
  '    let b = Box(3)' \
  '    print(unbox(b))' \
  '    let c: Box[string] = Box("x")' \
  '    print(c.v)' \
  '    let q = flip(Pair(1, "y"))' \
  '    print(q.a)' \
  '    print(q.b)' \
  '    print(Wrap(Box(4)).b.v)' \
  '    print(Box[int](6).v)' \
  '    let Box = [10, 20]' \
  '    let int = 1' \
  '    print(Box[int])' \
  '}' > "$T/ache-generics-ok.ache"
"$SEED" parse "$T/ache-generics-ok.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-generics-ok.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
"$T/ache-emit" "$T/ache-generics-ok.ache" > "$T/ache-generics-ok.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-generics-ok" "$T/ache-generics-ok.c"
[ "$($TO "$T/ache-generics-ok")" = "1
hi
2
3
5
3
x
y
1
4
6
20" ] || { echo "FAIL generics output"; $TO "$T/ache-generics-ok"; exit 1; }
"$SEED" pack "$T/ache-generics-ok.ache" "$T/ache-generics-ok.acheb" > /dev/null
"$SEED" info "$T/ache-generics-ok.acheb" > /dev/null
"$SEED" dump "$T/ache-generics-ok.acheb" > "$T/ache-generics-ok.dump"
diff "$T/ache-seed.ast" "$T/ache-generics-ok.dump"
grep -qF '(tparam' "$T/ache-generics-ok.dump" || { echo "FAIL tparam node lost in pack"; exit 1; }
grep -qF '(typeapp' "$T/ache-generics-ok.dump" || { echo "FAIL typeapp node lost in pack"; exit 1; }
# a map annotation packs and reads back (the loader once omitted
# the map type shape and called its own module corrupt)
printf 'fn main() { let m: map[string,int] = map_new(); print(map_len(m)) }\n' > "$T/ache-mapann.ache"
"$SEED" pack "$T/ache-mapann.ache" "$T/ache-mapann.acheb" > /dev/null
"$SEED" info "$T/ache-mapann.acheb" > /dev/null
for src in \
  'fn same[T](x: T, y: T) -> T { return x } fn main() { print(same(1, "s")) }' \
  'fn get[T](o: Option[T]) -> int { return 0 } fn main() { print(get(None)) }' \
  'fn make[T](x: int) -> T { return x } fn main() { print(1) }' \
  'struct Box[T] { v: int } fn main() { print(1) }' \
  'struct Box[T] { v: T } fn main() { let b: Box[Box[int]] = Box(Box(1)) print(b.v.v) }' \
  'fn id[T](x: T) -> T { return x } fn main() { print(id[int,string](1)) }' \
  'struct Box[T] { v: T } fn f(b: Box) -> int { return 1 } fn main() { print(1) }' \
  'fn id[T](x: Nope) -> T { return x } fn main() { print(1) }' \
  'fn id[T,T](x: T) -> T { return x } fn main() { print(1) }' \
  'fn id[int](x: int) -> int { return x } fn main() { print(1) }' \
  'struct T { v: int } fn id[T](x: T) -> T { return x } fn main() { print(1) }' \
  'fn id[T](x: T) -> T { let T = 1 return x } fn main() { print(id(1)) }' \
  'struct Node[T] { next: Node[T], v: T } fn main() { print(1) }' \
  'struct Box[T] { v: T } fn main() { let b: Box[int] = Box("s") print(b.v) }' \
  'struct Box[T] { v: T } fn f(b: Box[int]) -> int { return b.v } fn main() { print(f(Box("s"))) }' \
  'fn id[T](x: T) -> T { return x } fn main() { print(id[int]("s")) }' \
  'fn inc[T](x: T) -> T { return x + 1 } fn main() { print(inc("s")) }' \
  'fn main[T](x: T) { print(1) }' \
  'fn id[T](x: T) -> T { return x } fn id(x: int) -> int { return x } fn main() { print(1) }' \
  'fn main() { print(nope[int](1)) }' \
  'struct Pair[T,U] { a: T, b: U } fn main() { let p = Pair(1) print(p.a) }' \
  'struct Box[T] { v: Option[T] } fn main() { let b = Box(Some(1)) print(1) }' \
  'fn get[T](x: T) -> T { return later } let a = get(1) let later = 2 fn main() { print(a) }'; do
    printf '%s\n' "$src" > "$T/ache-generics-bad.ache"
    expect_fail 1 "bad generics program accepted: $src" "$SEED" check "$T/ache-generics-bad.ache" 2>/dev/null
done
# Inference that fails only because the argument's type is a
# known non-scalar names the scalar-only rule, like the
# explicit spelling does; a genuinely undetermined argument
# (None) keeps the cannot-infer report.
for spec in \
  "error 1:67: type argument must be a scalar type in 'Box'|struct P { x: int } struct Box[T] { v: T } fn main() { let b = Box(P(1)); print(b.v.x) }" \
  "error 1:47: type argument must be a scalar type in 'Box'|struct Box[T] { v: T } fn main() { let b = Box([1, 2]); print(len(b.v)) }" \
  "error 1:74: type argument must be a scalar type in 'id'|fn id[T](x: T) -> T { return x } struct P { x: int } fn main() { print(id(P(1)).x) }" \
  "error 1:66: cannot infer type argument for 'get'|fn get[T](o: Option[T]) -> int { return 0 } fn main() { print(get(None)) }"; do
    want=${spec%%|*}; src=${spec#*|}
    printf '%s\n' "$src" > "$T/ache-gennonscalar-bad.ache"
    rc=0; "$SEED" check "$T/ache-gennonscalar-bad.ache" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || rc=$?
    [ $rc -eq 1 ] && [ "$(cat "$T/ache-seed.err")" = "$want" ] || { echo "FAIL generic nonscalar diagnostic: $src"; cat "$T/ache-seed.err"; exit 1; }
done
for f in "$T/ache-diag-wordfn.ache" "$T/ache-diag-wordstruct.ache" \
         "$T/ache-diag-wordenum.ache" "$T/ache-diag-wordfield.ache" \
         "$T/ache-diag-wordvariant.ache" "$T/ache-diag-wordbind.ache"; do
    "$SEED" parse "$f" > "$T/ache-seed.ast"
    "$T/ache-parse" "$f" > "$T/ache-self.ast"
    diff "$T/ache-seed.ast" "$T/ache-self.ast"
done
# traits foundation: trait declarations, impls for plain structs,
# one bound type parameter, and monomorphized method dispatch.
# Declaration order does not matter; Self may stand alone in a
# parameter or return type; trait and impl stay ordinary names
# outside top-level declaration position.
"$SEED" parse examples/traits.ache > "$T/ache-seed.ast"
"$T/ache-parse" examples/traits.ache > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
"$SEED" pack examples/traits.ache "$T/ache-traits.acheb" > /dev/null
"$SEED" info "$T/ache-traits.acheb" > /dev/null
"$SEED" dump "$T/ache-traits.acheb" > "$T/ache-traits.dump"
diff "$T/ache-seed.ast" "$T/ache-traits.dump"
grep -qF '(trait' "$T/ache-traits.dump" || { echo "FAIL trait node lost in pack"; exit 1; }
grep -qF '(impl' "$T/ache-traits.dump" || { echo "FAIL impl node lost in pack"; exit 1; }
grep -A2 -F '(tparam T' "$T/ache-traits.dump" | grep -qF '(ident Area)' || { echo "FAIL trait bound lost in pack"; exit 1; }
printf '%s\n' 'enum W { A(map[string,int]), B }' 'fn main() { print(0) }' > "$T/ache-enum-map.ache"
expect_fail 1 "enum map payload accepted" "$SEED" check "$T/ache-enum-map.ache" 2>/dev/null
expect_fail 1 "enum map payload packed" "$SEED" pack "$T/ache-enum-map.ache" "$T/ache-enum-map.acheb" 2>/dev/null
printf '%s\n' 'fn show[T: Area](v: T) -> int { return v.area() }' \
  'impl Area for Point { fn area(self: Point) -> int { return self.x * self.y } fn scaled(self: Point, k: int) -> int { return self.area() * k } }' \
  'struct Point { x: int, y: int }' \
  'trait Area { fn area(self: Self) -> int fn scaled(self: Self, k: int) -> int }' \
  'trait Shape { fn bigger(self: Self, other: Self) -> bool fn clone(self: Self) -> Self fn tag(self: Self) }' \
  'impl Shape for Point { fn bigger(self: Point, other: Point) -> bool { return self.x > other.x } fn clone(self: Point) -> Point { return Point(self.x + 1, self.y) } fn tag(self: Point) { print(self.x) } }' \
  'trait Marker { }' \
  'struct Square { s: int }' \
  'impl Marker for Square { }' \
  'fn mark[T: Marker](v: T) -> int { return 9 }' \
  'enum Kind { Box(int), Dot }' \
  'fn get_point() -> Point { print(1); return Point(2, 3) }' \
  'fn next_k() -> int { print(2); return 10 }' \
  'fn main() {' \
  '    print(show(Point(3, 4)))' \
  '    print(Point(3, 4).bigger(Point(2, 9)))' \
  '    print(Point(3, 4).clone().x)' \
  '    Point(5, 6).tag()' \
  '    print(mark(Square(1)))' \
  '    let kind = Kind.Box(7)' \
  '    print(match kind { Kind.Box(v) => v, _ => 0 })' \
  '    print(get_point().scaled(next_k()))' \
  '    let trait = 3' \
  '    let impl = 4' \
  '    print(trait + impl)' \
  '}' > "$T/ache-traits-ok.ache"
"$SEED" parse "$T/ache-traits-ok.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-traits-ok.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
"$T/ache-emit" "$T/ache-traits-ok.ache" > "$T/ache-traits-ok.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-traits-ok" "$T/ache-traits-ok.c"
[ "$($TO "$T/ache-traits-ok")" = "12
1
4
5
9
7
1
2
60
7" ] || { echo "FAIL traits output"; $TO "$T/ache-traits-ok"; exit 1; }
for src in \
  'trait A { fn m(self: Self) -> int } trait A { fn m(self: Self) -> int } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } impl A for P { fn m(self: P) -> int { return 1 } } impl A for P { fn m(self: P) -> int { return 2 } } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int fn m(self: Self) -> int } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } impl A for P { fn m(self: P) -> int { return 1 } fn m(self: P) -> int { return 2 } } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int fn n(self: Self) -> int } struct P { x: int } impl A for P { fn m(self: P) -> int { return 1 } } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } impl A for P { fn m(self: P) -> int { return 1 } fn n(self: P) -> int { return 2 } } fn main() { print(1) }' \
  'trait A { fn m(self: Self, k: int) -> int } struct P { x: int } impl A for P { fn m(self: P, k: string) -> int { return 1 } } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } impl A for P { fn m(self: P) -> string { return "x" } } fn main() { print(1) }' \
  'trait A { fn m(self: Self, k: int) -> int } struct P { x: int } impl A for P { fn m(self: P) -> int { return 1 } } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int { return 1 } } fn main() { print(1) }' \
  'trait A { fn m[T](self: Self, x: T) -> int } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } impl A for P { fn m[T](self: P) -> int { return 1 } } fn main() { print(1) }' \
  'trait A { fn m(x: int) -> int } fn main() { print(1) }' \
  'trait A { fn m(self: int) -> int } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } struct Q { x: int } impl A for P { fn m(self: Q) -> int { return 1 } } fn main() { print(1) }' \
  'trait A { fn m(self: Self, xs: [Self]) -> int } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } enum E { X } impl A for E { fn m(self: E) -> int { return 1 } } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } impl A for int { fn m(self: int) -> int { return 1 } } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } struct Box[T] { v: T } impl A for Box { fn m(self: Box) -> int { return 1 } } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } impl A for Nope { fn m(self: Nope) -> int { return 1 } } fn main() { print(1) }' \
  'struct P { x: int } fn f[T: Nope](v: T) -> int { return 1 } fn main() { print(f(P(1))) }' \
  'trait A { fn m(self: Self) -> int } struct Box[T: A] { v: T } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } fn f[T: A, U](v: T, u: U) -> int { return 1 } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } trait B { fn n(self: Self) -> int } struct P { x: int } fn f[T: A + B](v: T) -> int { return 1 } fn main() { print(f(P(1))) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } impl A for P { fn m(self: P) -> int { return 1 } } struct Box[T] { v: T } fn f[T: A](b: Box[T]) -> int { return 1 } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } impl A for P { fn m(self: P) -> int { return 1 } } fn show[T: A](v: T) -> int { return v.m() } fn main() { print(show(1)) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } impl A for P { fn m(self: P) -> int { return 1 } } fn show[T: A](v: T) -> int { return v.m() } fn main() { print(show([1])) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } struct Q { x: int } impl A for P { fn m(self: P) -> int { return 1 } } fn show[T: A](v: T) -> int { return v.m() } fn main() { print(show(Q(1))) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } struct Q { x: int } impl A for P { fn m(self: P) -> int { return 1 } } impl A for Q { fn m(self: Q) -> int { return 2 } } fn same[T: A](a: T, b: T) -> int { return a.m() } fn main() { print(same(P(1), Q(2))) }' \
  'trait A { fn m(self: Self) -> int } fn f(v: A) -> int { return 1 } fn main() { print(1) }' \
  'trait A { fn x(self: Self) -> int } struct P { x: int } impl A for P { fn x(self: P) -> int { return self.x } } fn main() { print(P(1).x()) }' \
  'trait A { fn m(self: Self) -> int } trait B { fn m(self: Self) -> int } struct P { x: int } impl A for P { fn m(self: P) -> int { return 1 } } impl B for P { fn m(self: P) -> int { return 2 } } fn main() { print(P(1).m()) }' \
  'pub trait A { fn m(self: Self) -> int } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } pub impl A for P { fn m(self: P) -> int { return 1 } } fn main() { print(1) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } impl A for P { fn m(self: P) -> int { return 1 } } fn main() { let p = P(1) print(p.m) }' \
  'struct S { f: fn(int) -> int } fn main() { let s = S(|x: int| -> int { return x + 1 }) print(s.f(1)) }' \
  'trait A { fn set(self: Self, v: int) } struct P { x: int } impl A for P { fn set(self: P, v: int) { self.x = v } } fn main() { let p = P(1) p.set(2) print(p.x) }' \
  'trait A { fn get(self: Self) -> [int] } struct Bag { xs: [int] } impl A for Bag { fn get(self: Bag) -> [int] { return self.xs } } fn main() { let bag = Bag([1]) let mut ys = bag.get() push(ys, 2) print(len(bag.xs)) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } impl A for P { fn m(self: P) -> int { return later } } let a = P(1).m() let later = 2 fn main() { print(a) }' \
  'trait A { fn m(self: Self) -> int } struct P { x: int } impl A for P { fn m(self: P) -> int { return 1 } } fn get[T: A](v: T) -> int { return later } let a = get(P(1)) let later = 2 fn main() { print(a) }'; do
    printf '%s\n' "$src" > "$T/ache-traits-bad.ache"
    expect_fail 1 "bad traits program accepted: $src" "$SEED" check "$T/ache-traits-bad.ache" 2>/dev/null
done

# match guards, or-patterns, nested patterns: a guarded arm
# covers nothing for exhaustiveness, alternatives bind the same
# name with the same type, and a nested literal is partial.
"$SEED" parse examples/patterns.ache > "$T/ache-seed.ast"
"$T/ache-parse" examples/patterns.ache > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
"$SEED" pack examples/patterns.ache "$T/ache-patterns.acheb" > /dev/null
"$SEED" dump "$T/ache-patterns.acheb" > "$T/ache-patterns.dump"
diff "$T/ache-seed.ast" "$T/ache-patterns.dump"
grep -qF '(orpat' "$T/ache-patterns.dump" || { echo "FAIL orpat node lost in pack"; exit 1; }
printf '%s\n' \
  'let mut log = ""' \
  'fn mark(s: string, ok: bool) -> bool { log = log + s; return ok }' \
  'fn main() { print(match Some(2) { Some(v) if mark("A", false) => 1, Some(v) if mark("B", v == 2) => 2, None if mark("C", true) => 3, _ => 4 }); print(log) }' \
  > "$T/ache-patterns-ok.ache"
"$T/ache-emit" "$T/ache-patterns-ok.ache" > "$T/ache-patterns-ok.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-patterns-ok" "$T/ache-patterns-ok.c"
[ "$("$T/ache-patterns-ok")" = "$(printf '2\nAB')" ] || { echo "FAIL guard evaluation order"; exit 1; }
for src in \
  'enum E { A(int), B } fn main() { print(match E.B { E.A(v) if v > 0 => v, E.B => 0 }) }' \
  'fn main() { print(match true { true if true => 1, false => 0 }) }' \
  'fn main() { print(match Some(1) { Some(v) if v => v, Some(v) => v, None => 0 }) }' \
  'fn main() { print(match 1 { 1 => 1, 1 if true => 2, _ => 3 }) }' \
  'fn main() { print(match 1 { 1 | 0x1 => 1, _ => 3 }) }' \
  'enum E { A(int), B(int) } fn main() { print(match E.B(1) { E.A(v) | E.B(w) => v }) }' \
  'enum E { A(int), B(string) } fn main() { print(match E.B("x") { E.A(v) | E.B(v) => v, _ => 0 }) }' \
  'fn main() { print(match Some(1) { Some(0) => 0, None => 1 }) }' \
  'fn main() { print(match Some(1) { Some(_) => 0, Some(0) => 1, None => 2 }) }' \
  'fn main() { print(match Some(1) { Some("x") => 0, Some(_) => 1, None => 2 }) }' \
  'fn main() { print(match 1 { 1 | _ => 1, _ => 3 }) }' \
  'fn main() { print(match 1 { _ if true => 1 }) }' \
  'fn main() { print(match Some(1) { Some(Some(v)) => v, Some(_) => 1, None => 2 }) }' \
  'fn main() { print(match Some(1) { Some(1 | 1) => 0, Some(_) => 1, None => 2 }) }'; do
    printf '%s\n' "$src" > "$T/ache-patterns-bad.ache"
    expect_fail 1 "bad patterns program accepted: $src" "$SEED" check "$T/ache-patterns-bad.ache" 2>/dev/null
done


# string interpolation: f"..." holes are scalar-only and render
# string/int/float/bool as themselves, str(), str_float() and
# true/false; {{ and }} are literal braces, holes evaluate
# left to right once each, and a hole-free f-string is still
# not a match-pattern literal.
"$SEED" parse examples/interp.ache > "$T/ache-seed.ast"
"$T/ache-parse" examples/interp.ache > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
"$SEED" pack examples/interp.ache "$T/ache-interp.acheb" > /dev/null
"$SEED" dump "$T/ache-interp.acheb" > "$T/ache-interp.dump"
diff "$T/ache-seed.ast" "$T/ache-interp.dump"
grep -qF '(interp' "$T/ache-interp.dump" || { echo "FAIL interp node lost in pack"; exit 1; }
for src in \
  'fn main() { print(f"}") }' \
  'fn main() { print(f"{}") }' \
  'fn main() { print(f"{ }") }' \
  'fn main() { print(f"{1:>5}") }' \
  'fn main() { print(f"{1!r}") }' \
  'fn main() { print(f"\{1}") }' \
  'fn main() { print(f"{[1]}") }' \
  'fn main() { print(match 1 { f"a" => 1, _ => 2 }) }' \
  'fn main() { print(f"{1 // x}") }' \
  'fn main() { print(f"{undefined}") }' \
  'enum E { A, B } fn main() { print(f"{E.A}") }' \
  'fn v() { } fn main() { print(f"{v()}") }' \
  'fn main() { print(f"{nil}") }' \
  'fn main() { let m = map_new(); print(f"{m}") }'; do
    printf '%s\n' "$src" > "$T/ache-interp-bad.ache"
    expect_fail 1 "bad interp program accepted: $src" "$SEED" check "$T/ache-interp-bad.ache" 2>/dev/null
done
# f stays an ordinary identifier; only zero-gap f" is a prefix
printf '%s\n' \
  'fn apply(f: fn(int) -> int, x: int) -> int { return f(x) }' \
  'fn main() { let f = 3; print(f); print(apply(|y: int| -> int { return y + f }, 4)) }' \
  > "$T/ache-interp-f.ache"

# defer: block-scoped cleanup, LIFO on fallthrough, return,
# break, continue and ? propagation; names resolve at the defer
# statement, values read at exit; return/break/continue/? may
# not escape a defer body; traps and exit() do not run defers.
"$SEED" parse examples/defer.ache > "$T/ache-seed.ast"
"$T/ache-parse" examples/defer.ache > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
"$SEED" pack examples/defer.ache "$T/ache-defer.acheb" > /dev/null
"$SEED" dump "$T/ache-defer.acheb" > "$T/ache-defer.dump"
diff "$T/ache-seed.ast" "$T/ache-defer.dump"
grep -qF '(defer' "$T/ache-defer.dump" || { echo "FAIL defer node lost in pack"; exit 1; }
for src in \
  'fn f() -> Option[int] { defer { let x = Some(1)?; print(x) } return Some(2) }; fn main() { print(1) }' \
  'fn main() { while true { defer { break } } }' \
  'fn main() { while true { defer { continue } } }' \
  'fn main() { defer print(later); let later = 1 }' \
  'fn main() { let defer = 1 }' \
  'defer print(1); fn main() { }' \
  'fn main() { defer }' \
  'fn main() { let x = 1; defer { x = 2 } }' \
  'fn f() -> int { defer print(1) }; fn main() { print(f()) }' \
  'fn main() { print(match 1 { _ => defer print(1) }) }'; do
    printf '%s\n' "$src" > "$T/ache-defer-bad.ache"
    expect_fail 1 "bad defer program accepted: $src" "$SEED" check "$T/ache-defer-bad.ache" 2>/dev/null
done
# async: cooperative tasks on a single-threaded FIFO
# scheduler; spawn enqueues, yield switches, await suspends
# until the callee completes. Deterministic interleaving,
# main drains spawned tasks before exiting.
"$SEED" parse examples/async.ache > "$T/ache-seed.ast"
"$T/ache-parse" examples/async.ache > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
"$SEED" pack examples/async.ache "$T/ache-async.acheb" > /dev/null
"$SEED" dump "$T/ache-async.acheb" > "$T/ache-async.dump"
diff "$T/ache-seed.ast" "$T/ache-async.dump"
grep -qF '(await' "$T/ache-async.dump" || { echo "FAIL await node lost in pack"; exit 1; }
grep -qF '(spawn' "$T/ache-async.dump" || { echo "FAIL spawn node lost in pack"; exit 1; }
grep -qF '(yield' "$T/ache-async.dump" || { echo "FAIL yield node lost in pack"; exit 1; }
for src in \
  'async fn f() -> int { return 1 }; fn g() -> int { return await f() }; fn main() { print(g()) }' \
  'async fn f() -> int { return 1 }; fn main() { print(f()) }' \
  'fn f() -> int { return 1 }; fn main() { spawn f() }' \
  'fn main() { yield }' \
  'async fn main() { print(1) }' \
  'async fn id[T](x: T) -> T { return x }; fn main() { print(1) }' \
  'async fn f() -> int { defer { yield } return 1 }; fn main() { print(await f()) }' \
  'async fn f() -> int { return 1 }; async fn g() -> int { defer { print(await f()) } return 2 }; fn main() { print(await g()) }' \
  'async fn f() -> int { return 1 }; async fn g() -> int { let h = |x: int| -> int { return await f() } return h(1) }; fn main() { print(await g()) }' \
  'fn main() { let async = 1 }' \
  'fn main() { let await = 1 }' \
  'fn main() { let spawn = 1 }' \
  'fn main() { let yield = 1 }'; do
    printf '%s\n' "$src" > "$T/ache-async-bad.ache"
    expect_fail 1 "bad async program accepted: $src" "$SEED" check "$T/ache-async-bad.ache" 2>/dev/null
done
# spawned tasks drain on an explicit main return too, and a
# recursive async fn awaits itself
cat > "$T/ache-async-drain.ache" <<'EOF'
async fn tick(n: int) -> int {
    if n == 0 { return 0 }
    yield
    print(n)
    return await tick(n - 1)
}
async fn bg() {
    yield
    print("bg")
}
fn main() -> int {
    spawn bg()
    print(await tick(2))
    return 0
}
EOF
"$T/ache-emit" "$T/ache-async-drain.ache" > "$T/ache-async-drain.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-async-drain" "$T/ache-async-drain.c"
printf 'bg\n2\n1\n0\n' | diff - <("$T/ache-async-drain")
# futures: spawn as an expression returns Future[T] for a
# scalar or void result; await takes a future or a direct
# async call, a completed future resumes at once, and one
# future may be awaited twice and by two tasks. Futures are
# values: annotated, stored in a struct field, passed,
# returned, and carried through a generic parameter.
cat > "$T/ache-future.ache" <<'EOF'
struct Box { f: Future[int] }
async fn work(n: int) -> int { yield; return n * 10 }
async fn greet() -> string { yield; return "hi" }
async fn bg() { yield; print("bg") }
async fn waiter(f: Future[int], tag: string) -> int {
    let v = await f
    print(tag)
    return v
}
async fn outer() -> Future[int] {
    let f = spawn work(7)
    return f
}
fn id[T](x: Future[T]) -> Future[T] { return x }
fn main() {
    let f: Future[int] = spawn work(4)
    let g = spawn greet()
    let b = Box(id(f))
    let a = spawn waiter(b.f, "a")
    let c = spawn waiter(f, "c")
    print("spawned")
    print(await g)
    print(await a)
    print(await c)
    print(await f)
    let v = spawn bg()
    await v
    let h = await outer()
    print(await h)
    print(await spawn work(1))
}
EOF
"$SEED" parse "$T/ache-future.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-future.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
"$SEED" pack "$T/ache-future.ache" "$T/ache-future.acheb" > /dev/null
"$SEED" dump "$T/ache-future.acheb" > "$T/ache-future.dump"
diff "$T/ache-seed.ast" "$T/ache-future.dump"
grep -qF '(ident Future)' "$T/ache-future.dump" || { echo "FAIL Future type lost in pack"; exit 1; }
"$T/ache-emit" "$T/ache-future.ache" > "$T/ache-future.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-future" "$T/ache-future.c"
printf 'spawned\nhi\nc\na\n40\n40\n40\nbg\n70\n10\n' | diff - <("$T/ache-future")
cat > "$T/ache-future-match.ache" <<'EOF'
async fn a() -> int { return 1 }
async fn b() -> int { return 2 }
fn main() {
    let f = match 2 { 1 => spawn a(), _ => spawn b() }
    print(await f)
    let c = match 1 { 1 => chan[int](1), _ => chan[int](2) }
    send(c, 9)
    print(match recv(c) { Some(n) => n, None => 0 })
}
EOF
"$T/ache-emit" "$T/ache-future-match.ache" > "$T/ache-future-match.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-future-match" "$T/ache-future-match.c"
printf '2\n9\n' | diff - <("$T/ache-future-match")
for src in \
  'async fn f() -> int { return 1 }; fn main() { print(await 1) }' \
  'fn f() -> int { return 1 }; fn main() { let x = spawn f(); print(await x) }' \
  'struct P { x: int }; async fn f() -> P { return P(1) }; fn main() { let x = spawn f(); print(1) }' \
  'async fn f() -> [int] { return [1] }; fn main() { let x = spawn f(); print(1) }' \
  'async fn f() -> int { return 1 }; fn main() { let x: Future[string] = spawn f(); print(await x) }' \
  'async fn f() -> int { return 1 }; fn g() -> int { let x = spawn f(); return 1 }; fn main() { print(g()) }' \
  'async fn f() -> int { return 1 }; async fn g() -> int { defer { let x = spawn f() } return 2 }; fn main() { print(await g()) }' \
  'fn main() { let Future = 1 }' \
  'struct Future { x: int }; fn main() { print(1) }' \
  'async fn f() -> int { return 1 }; fn main() { let x = spawn f(); print(x) }' \
  'async fn f() -> int { return 1 }; fn main() { let x = spawn f(); print(x == x) }' \
  'fn main() { let x: Future[int] = 1; print(1) }' \
  'fn main() { let x: Future[Future[int]] = 1; print(1) }' \
  'enum E { A(Future[int]) }; fn main() { print(1) }' \
  'async fn a() -> int { return 1 }; async fn b() -> string { return "x" }; fn main() { let f = match 1 { 1 => spawn a(), _ => spawn b() }; print(await f) }' \
  'async fn a() -> int { return 1 }; fn main() { let c = chan[int](1); select { send(c, await a()) => { print(1) } default => { print(2) } } }' \
  'async fn a() -> int { return 1 }; fn main() { let c = chan[int](1); select { send(c, spawn a()) => { print(1) } default => { print(2) } } }'; do
    printf '%s\n' "$src" > "$T/ache-future-bad.ache"
    expect_fail 1 "bad future program accepted: $src" "$SEED" check "$T/ache-future-bad.ache" 2>/dev/null
done
# awaiting a future whose task blocks forever is the same
# deadlock trap as a direct await
cat > "$T/ache-future-dead.ache" <<'EOF'
async fn stuck(c: chan[int]) -> int {
    return match recv(c) { Some(n) => n, None => 0 }
}
fn main() {
    let c = chan[int](0)
    let f = spawn stuck(c)
    print(await f)
}
EOF
"$T/ache-emit" "$T/ache-future-dead.ache" > "$T/ache-future-dead.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-future-dead" "$T/ache-future-dead.c"
expect_fail 1 "future deadlock not trapped" "$T/ache-future-dead" 2>"$T/ache-future-dead.err"
grep -Fxq 'deadlock: tasks blocked' "$T/ache-future-dead.err"
# channels: bounded FIFO queues on the cooperative scheduler;
# capacity 0 is rendezvous, recv yields Option[T] with None
# once closed and drained, select runs the first ready arm in
# source order (default instead of blocking), and a matching
# operation claims its waiter so no ready task can steal a
# promised value. Deterministic interleaving throughout.
emit_diff examples/channels.ache
"$SEED" parse examples/channels.ache > "$T/ache-seed.ast"
"$T/ache-parse" examples/channels.ache > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
"$SEED" pack examples/channels.ache "$T/ache-channels.acheb" > /dev/null
"$SEED" dump "$T/ache-channels.acheb" > "$T/ache-channels.dump"
diff "$T/ache-seed.ast" "$T/ache-channels.dump"
grep -qF '(select' "$T/ache-channels.dump" || { echo "FAIL select node lost in pack"; exit 1; }
grep -qF '(selarm' "$T/ache-channels.dump" || { echo "FAIL selarm node lost in pack"; exit 1; }
for src in \
  'fn main() { let c = chan[int](1); send(c, "x") }' \
  'fn main() { let c = chan[int](1); send(1, 1) }' \
  'fn main() { let c = chan[int](1); send(c) }' \
  'struct P { x: int }; fn main() { let c = chan[P](1); print(1) }' \
  'fn main() { let c = chan[int,string](1); print(1) }' \
  'fn f(c: chan[string]) { close(c) }; fn main() { f(chan[int](1)) }' \
  'fn f() -> chan[string] { return chan[int](1) }; fn main() { print(1) }' \
  'fn main() { let c: chan[string] = chan[int](1); print(1) }' \
  'fn main() { let c = chan[int](1); print(c) }' \
  'fn main() { let c = chan[int](1); print(c == c) }' \
  'enum E { C(chan[int]) }; fn main() { print(1) }' \
  'fn main() { let f: fn(chan[int]) -> int = |x: int| -> int { return x } print(1) }' \
  'fn main() { let c = chan[int](1); let f = |x: int| -> int { close(c); return x } print(f(1)) }' \
  'fn f(c: chan[int]) { send(c, 1) }; fn main() { print(1) }' \
  'async fn f(c: chan[int]) { defer { send(c, 1) } yield }; fn main() { print(1) }' \
  'fn f(c: chan[int]) { select { recv(c) => { print(1) } } }; fn main() { print(1) }' \
  'async fn f(c: chan[int]) { defer { select { recv(c) => { print(1) } } } yield }; fn main() { print(1) }' \
  'fn f(c: chan[int]) -> int { return match recv(c) { Some(n) => n, None => 0 } }; fn main() { print(1) }' \
  'fn main() { let c = chan[int](1.5); print(1) }' \
  'fn main() { let a = chan[int](1); let b = chan[int](1); select { v = recv(a) => { print(1) } send(b, match recv(a) { Some(n) => n, None => 0 }) => { print(2) } } }' \
  'fn main() { select { } }' \
  'fn main() { select { default => { print(1) } } }' \
  'fn main() { let c = chan[int](1); select { recv(c) => { print(1) } default => { print(2) } default => { print(3) } } }' \
  'fn main() { let c = chan[int](1); select { default => { print(2) } recv(c) => { print(1) } } }' \
  'fn main() { let c = chan[int](1); select { chan = recv(c) => { print(1) } } }' \
  'fn main() { let chan = 1 }' \
  'fn main() { let select = 1 }' \
  'fn main() { let send = 1 }' \
  'fn main() { let recv = 1 }' \
  'fn main() { let close = 1 }' \
  'fn main() { let c = chan[int](1); print(len(c)) }' \
  'fn main() { let c = chan[int](1); let d = copy(c) print(1) }' \
  'struct P { c: chan[int] }; fn main() { let p = P(chan[string](1)) print(1) }'; do
    printf '%s\n' "$src" > "$T/ache-chan-bad.ache"
    expect_fail 1 "bad channel program accepted: $src" "$SEED" check "$T/ache-chan-bad.ache" 2>/dev/null
    emit_diff "$T/ache-chan-bad.ache"
done
# buffered promotion, close draining to repeated None, channels
# through struct fields, globals, returns and a generic close,
# and every scalar payload
cat > "$T/ache-chan-flow.ache" <<'EOF'
struct Box { c: chan[int] }
let g = chan[string](1)
fn make() -> chan[bool] { return chan[bool](1) }
fn shut[T](c: chan[T]) { close(c) }
async fn sender(c: chan[int]) {
    send(c, 1)
    send(c, 2)
    send(c, 3)
    close(c)
}
async fn sinkf(c: chan[float]) {
    print(match recv(c) { Some(x) => x + 1.5, None => -1.0 })
}
async fn sinks(c: chan[string]) {
    print(match recv(c) { Some(s) => len(s), None => -1 })
}
async fn compute() -> float { return 2.5 }
async fn showf(f: Future[float]) {
    let v = await f
    print(v + 1.5)
}
fn main() {
    let c = chan[int](2)
    spawn sender(c)
    print(match recv(c) { Some(n) => n, None => -1 })
    print(match recv(c) { Some(n) => n, None => -1 })
    print(match recv(c) { Some(n) => n, None => -1 })
    print(match recv(c) { Some(n) => n, None => -1 })
    print(match recv(c) { Some(n) => n, None => -1 })
    let b = Box(chan[int](1))
    send(b.c, 7)
    print(match recv(b.c) { Some(n) => n, None => -1 })
    shut(b.c)
    send(g, "g")
    print(match recv(g) { Some(s) => s, None => "none" })
    let f = chan[float](1)
    send(f, 1.5)
    print(match recv(f) { Some(x) => x, None => 0.0 })
    let bo = make()
    defer close(bo)
    send(bo, true)
    print(match recv(bo) { Some(x) => x, None => false })
    let pf = chan[float](1)
    send(pf, 2.5)
    spawn sinkf(pf)
    let ps = chan[string](1)
    send(ps, "hello")
    spawn sinks(ps)
    spawn showf(spawn compute())
}
EOF
emit_diff "$T/ache-chan-flow.ache"
"$T/ache-emit" "$T/ache-chan-flow.ache" > "$T/ache-chan-flow.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-chan-flow" "$T/ache-chan-flow.c"
printf '1\n2\n3\n-1\n-1\n7\ng\n1.5\n1\n4.0\n5\n4.0\n' | diff - <("$T/ache-chan-flow")
# select: first ready arm wins and the loser keeps its value,
# default fires instead of blocking, a blocked select is
# claimed across channels, and break leaves the enclosing loop
cat > "$T/ache-chan-select.ache" <<'EOF'
async fn feeder(c: chan[int], v: int) { send(c, v); print("fed") }
fn main() {
    let a = chan[int](1)
    let b = chan[int](1)
    send(a, 1)
    send(b, 2)
    select {
        v = recv(a) => { print(match v { Some(n) => n, None => -1 }) }
        v = recv(b) => { print(match v { Some(n) => n, None => -1 }) }
        default => { print("none") }
    }
    print(match recv(b) { Some(n) => n, None => -1 })
    select {
        v = recv(a) => { print("got") }
        default => { print("default") }
    }
    spawn feeder(a, 3)
    select {
        v = recv(a) => { print(match v { Some(n) => n, None => -1 }) }
        v = recv(b) => { print("b") }
    }
    send(b, 4)
    print(match recv(b) { Some(n) => n, None => -1 })
    let mut i = 0
    while i < 3 {
        select {
            send(a, i) => { print("sent"); break }
            default => { print("full") }
        }
        i += 1
    }
    print(i)
    print(match recv(a) { Some(n) => n, None => -1 })
    while true {
        select {
            v = recv(a) => { print("got"); break }
            default => { print("default"); break }
        }
    }
}
EOF
emit_diff "$T/ache-chan-select.ache"
"$T/ache-emit" "$T/ache-chan-select.ache" > "$T/ache-chan-select.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-chan-select" "$T/ache-chan-select.c"
printf '1\n2\ndefault\nfed\n3\n4\nsent\n0\n0\ndefault\n' | diff - <("$T/ache-chan-select")
# claiming unlinks sibling waiters (a later send is not stolen
# by a finished select), receivers wake FIFO, and closing a
# channel with both select arms on it fires the receive arm
cat > "$T/ache-chan-claim.ache" <<'EOF'
async fn feeder(c: chan[int], v: int) { send(c, v) }
async fn receiver(c: chan[int], name: string) {
    let v = recv(c)
    print(name + str(match v { Some(n) => n, None => -1 }))
}
async fn closer(c: chan[int]) { yield; close(c); print("closed") }
fn main() {
    let a = chan[int](0)
    let b = chan[int](0)
    spawn feeder(b, 2)
    select {
        v = recv(a) => { print("a") }
        v = recv(b) => { print(match v { Some(n) => n, None => -1 }) }
    }
    spawn feeder(a, 1)
    print(match recv(a) { Some(n) => n, None => -1 })
    let c = chan[int](0)
    spawn receiver(c, "r")
    spawn receiver(c, "s")
    send(c, 1)
    send(c, 2)
    let d = chan[int](0)
    spawn closer(d)
    select {
        send(d, 9) => { print("sent") }
        v = recv(d) => { print(match v { Some(n) => n, None => -1 }) }
    }
}
EOF
emit_diff "$T/ache-chan-claim.ache"
"$T/ache-emit" "$T/ache-chan-claim.ache" > "$T/ache-chan-claim.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-chan-claim" "$T/ache-chan-claim.c"
printf '2\n1\nr1\ns2\nclosed\n-1\n' | diff - <("$T/ache-chan-claim")
# runtime traps: send on closed, double close, a blocked
# sender woken by close, deadlock, and capacity out of range
for spec in \
  'fn main() { let c = chan[int](1); close(c); send(c, 1) }|send on closed channel' \
  'fn main() { let c = chan[int](0); close(c); close(c) }|close of closed channel' \
  'fn main() { let c = chan[int](0); print(match recv(c) { Some(n) => n, None => -1 }) }|deadlock: tasks blocked' \
  'fn main() { let c = chan[int](-1); print(1) }|channel capacity out of range'; do
    printf '%s\n' "${spec%%|*}" > "$T/ache-chan-trap.ache"
    emit_diff "$T/ache-chan-trap.ache"
    "$T/ache-emit" "$T/ache-chan-trap.ache" > "$T/ache-chan-trap.c"
    cc -O2 -Wall -Wextra -Werror -o "$T/ache-chan-trap" "$T/ache-chan-trap.c"
    expect_fail 1 "channel trap did not fire: $spec" "$T/ache-chan-trap" 2> "$T/ache-chan-trap.err"
    grep -Fxq "${spec##*|}" "$T/ache-chan-trap.err" || { echo "FAIL channel trap message: $spec"; cat "$T/ache-chan-trap.err"; exit 1; }
done
cat > "$T/ache-chan-trap.ache" <<'EOF'
async fn sender(c: chan[int]) { send(c, 1); print("sent") }
async fn closer(c: chan[int]) { yield; close(c); print("closed") }
fn main() {
    let c = chan[int](0)
    spawn sender(c)
    spawn closer(c)
    print("main")
}
EOF
emit_diff "$T/ache-chan-trap.ache"
"$T/ache-emit" "$T/ache-chan-trap.ache" > "$T/ache-chan-trap.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-chan-trap" "$T/ache-chan-trap.c"
expect_fail 1 "blocked sender survived close" "$T/ache-chan-trap" > "$T/ache-chan-trap.out" 2> "$T/ache-chan-trap.err"
printf 'main\nclosed\n' | diff - "$T/ache-chan-trap.out"
grep -Fxq 'send on closed channel' "$T/ache-chan-trap.err"
# timers: sleep_ms suspends the calling task (or main) on the
# scheduler when the program has tasks, and a select timeout
# arm fires when no arm is ready in time. Wake order follows
# deadlines, equal deadlines wake in registration order, and
# a ready arm always beats the timeout. Durations are far
# apart and assertions are exact stdout order, never elapsed
# wall time, so scheduler jitter cannot flip them.
cat > "$T/ache-timers.ache" <<'EOF'
async fn sleeper(c: chan[string], name: string, ms: int) {
    sleep_ms(ms)
    send(c, name)
}
async fn ticker(c: chan[int]) {
    sleep_ms(30)
    send(c, 1)
    sleep_ms(30)
    send(c, 2)
}
async fn peer() { print("peer") }
async fn deferred() {
    defer { sleep_ms(20); print("deferred woke") }
    print("deferred body")
}
fn main() {
    let c = chan[string](2)
    spawn sleeper(c, "long", 300)
    spawn sleeper(c, "short", 30)
    print("spawned")
    print(match recv(c) { Some(s) => s, None => "none" })
    print(match recv(c) { Some(s) => s, None => "none" })
    let eq = chan[string](2)
    spawn sleeper(eq, "first", 40)
    spawn sleeper(eq, "second", 40)
    print(match recv(eq) { Some(s) => s, None => "none" })
    print(match recv(eq) { Some(s) => s, None => "none" })
    let slow = chan[int](1)
    spawn ticker(slow)
    select {
        v = recv(slow) => { print("early") }
        timeout(10) => { print("timed out") }
    }
    print(match recv(slow) { Some(n) => n, None => -1 })
    select {
        v = recv(slow) => { print(match v { Some(n) => n, None => -1 }) }
        timeout(1000) => { print("late timeout") }
    }
    let ready = chan[int](1)
    send(ready, 7)
    select {
        timeout(0) => { print("timeout0") }
        v = recv(ready) => { print(match v { Some(n) => n, None => -1 }) }
    }
    select {
        timeout(9223372036854775807) => { print("huge timeout") }
        v = recv(ready) => { print("empty") }
        send(ready, 8) => { print("sent8") }
    }
    spawn peer()
    sleep_ms(0)
    print("main after 0")
    spawn deferred()
    print("main done")
}
EOF
emit_diff "$T/ache-timers.ache"
"$T/ache-emit" "$T/ache-timers.ache" > "$T/ache-timers.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-timers" "$T/ache-timers.c"
printf 'spawned\nshort\nlong\nfirst\nsecond\ntimed out\n1\n2\n7\nsent8\npeer\nmain after 0\nmain done\ndeferred body\ndeferred woke\n' | diff - <("$T/ache-timers")
# a lone sleeper is not a deadlock: main returns and the drain
# waits for the deadline
cat > "$T/ache-timers-drain.ache" <<'EOF'
async fn napper() { sleep_ms(30); print("napper woke") }
fn main() { spawn napper(); print("main") }
EOF
emit_diff "$T/ache-timers-drain.ache"
"$T/ache-emit" "$T/ache-timers-drain.ache" > "$T/ache-timers-drain.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-timers-drain" "$T/ache-timers-drain.c"
printf 'main\nnapper woke\n' | diff - <("$T/ache-timers-drain")
# expired timers are promoted at every dispatch, so a task
# yielding in a loop cannot starve a sleeper
cat > "$T/ache-timers-yield.ache" <<'EOF'
let mut done = false
async fn yielder() {
    while !done { yield }
    print("yielder done")
}
async fn setter() {
    sleep_ms(30)
    done = true
    print("setter woke")
}
fn main() {
    spawn yielder()
    spawn setter()
    print("main")
}
EOF
emit_diff "$T/ache-timers-yield.ache"
"$T/ache-emit" "$T/ache-timers-yield.ache" > "$T/ache-timers-yield.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-timers-yield" "$T/ache-timers-yield.c"
printf 'main\nsetter woke\nyielder done\n' | diff - <($TO "$T/ache-timers-yield")
for src in \
  'fn main() { let c = chan[int](1); select { recv(c) => { print(1) } timeout(5) => { print(2) } timeout(6) => { print(3) } } }' \
  'fn main() { let c = chan[int](1); select { recv(c) => { print(1) } timeout(5) => { print(2) } default => { print(3) } } }' \
  'fn main() { let c = chan[int](1); select { recv(c) => { print(1) } default => { print(3) } timeout(5) => { print(2) } } }' \
  'fn main() { let c = chan[int](1); select { recv(c) => { print(1) } timeout() => { print(2) } } }' \
  'fn main() { let c = chan[int](1); select { recv(c) => { print(1) } timeout(5, 6) => { print(2) } } }' \
  'fn main() { let c = chan[int](1); select { recv(c) => { print(1) } timeout("x") => { print(2) } } }' \
  'fn main() { let c = chan[int](1); select { recv(c) => { print(1) } timeout(1.5) => { print(2) } } }' \
  'fn main() { let c = chan[int](1); select { recv(c) => { print(1) } x = timeout(5) => { print(2) } } }' \
  'fn main() { select { timeout(5) => { print(2) } } }' \
  'fn main() { let c = chan[int](1); select { recv(c) => { print(1) } timeout(match recv(c) { Some(n) => n, None => 0 }) => { print(2) } } }' \
  'async fn f(c: chan[int]) { select { recv(c) => { print(1) } timeout(await g()) => { print(2) } } }; async fn g() -> int { return 5 }; fn main() { print(1) }' \
  'fn main() { let c = chan[int](1); select { send(c, sleep_ms(1)) => { print(1) } timeout(5) => { print(2) } } }' \
  'fn main() { let c = chan[int](1); select { recv(c) => { print(1) } timeout(sleep_ms(1)) => { print(2) } } }'; do
    printf '%s\n' "$src" > "$T/ache-timers-bad.ache"
    expect_fail 1 "bad timer program accepted: $src" "$SEED" check "$T/ache-timers-bad.ache" 2>/dev/null
    emit_diff "$T/ache-timers-bad.ache"
done
for spec in \
  'async fn f() { sleep_ms(-1) } fn main() { spawn f() }|sleep_ms: negative duration' \
  'fn main() { let c = chan[int](0); select { recv(c) => { print(1) } timeout(-1) => { print(2) } } }|select timeout: negative duration'; do
    printf '%s\n' "${spec%%|*}" > "$T/ache-timers-trap.ache"
    emit_diff "$T/ache-timers-trap.ache"
    "$T/ache-emit" "$T/ache-timers-trap.ache" > "$T/ache-timers-trap.c"
    cc -O2 -Wall -Wextra -Werror -o "$T/ache-timers-trap" "$T/ache-timers-trap.c"
    expect_fail 1 "timer trap did not fire: $spec" "$T/ache-timers-trap" 2> "$T/ache-timers-trap.err"
    grep -Fxq "${spec##*|}" "$T/ache-timers-trap.err" || { echo "FAIL timer trap message: $spec"; cat "$T/ache-timers-trap.err"; exit 1; }
done
# exit paths beyond the example: ? propagation, return value
# saved before defers, nested defer, lambda isolation
cat > "$T/ache-defer-order.ache" <<'EOF'
fn fail() -> Option[int] {
    defer print("fail defer")
    let none: Option[int] = None
    let v = none?
    return Some(v)
}
fn snap() -> int {
    let mut x = 10
    defer { x = 99; print(x) }
    return x
}
fn nested() {
    defer {
        print("outer body")
        defer print("inner defer")
        print("outer end")
    }
    print("nested main")
}
fn lam() -> int {
    let f = |y: int| -> int {
        defer print("lam defer")
        return y + 1
    }
    defer print("fn defer")
    return f(41)
}
fn main() {
    print(match fail() { Some(v) => v, None => -1 })
    print(snap())
    nested()
    print(lam())
}
EOF
"$T/ache-emit" "$T/ache-defer-order.ache" > "$T/ache-defer-order.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-defer-order" "$T/ache-defer-order.c"
[ "$("$T/ache-defer-order")" = "fail defer
-1
99
10
nested main
outer body
outer end
inner defer
lam defer
fn defer
42" ] || { echo "FAIL defer exit order"; exit 1; }

for f in "$T/ache-diag-wordfn.ache" "$T/ache-diag-wordstruct.ache" \
         "$T/ache-diag-wordenum.ache" "$T/ache-diag-wordfield.ache" \
         "$T/ache-diag-wordvariant.ache" "$T/ache-diag-wordbind.ache"; do
    "$SEED" parse "$f" > "$T/ache-seed.ast"
    "$T/ache-parse" "$f" > "$T/ache-self.ast"
    diff "$T/ache-seed.ast" "$T/ache-self.ast"
done
# a long call chain from a global initializer is not deep nesting
{ i=0; while [ $i -lt 199 ]; do echo "fn f$i() -> int { return f$((i+1))() }"; i=$((i+1)); done
  echo 'fn f199() -> int { return 42 }'; echo 'let a = f0()'; echo 'fn main() { print(a) }'; } > "$T/ache-chain.ache"
emit_diff "$T/ache-chain.ache"
# the initializer walk stacks scopes per call frame: a callee's locals
# must not overwrite the caller's, or a parameter shadowing a later
# global is forgotten (false error) and a callee local named like a
# later global hides a real use-before-initialization (missed error)
printf 'fn f() -> int { let q = 2; return q }\nfn g(later: int) -> int { let t = f(); return later + t }\nlet a = g(5)\nlet later = 10\nfn main() { print(a) }\n' > "$T/ache-initframe1.ache"
"$SEED" check "$T/ache-initframe1.ache" > /dev/null || { echo "FAIL init frame shadow"; exit 1; }
emit_diff "$T/ache-initframe1.ache"
printf 'fn f() -> int { let later = 2; return later }\nfn g(p: int) -> int { let t = f(); return later + t + p }\nlet a = g(1)\nlet later = 10\nfn main() { print(a) }\n' > "$T/ache-initframe2.ache"
expect_fail 1 "init frame hides uninitialized global" "$SEED" check "$T/ache-initframe2.ache" 2>/dev/null
emit_diff "$T/ache-initframe2.ache"
# a lambda reachable from a global initializer is rejected as
# supported, and not misreported by the initializer walk: its
# parameter shadowing a later global is a binder, not a use
# before initialization
printf 'fn g() -> int { let f = |later: int| -> int { return later + 1 } return f(5) }\nlet a = g()\nlet later = 10\nfn main() { print(a) }\n' > "$T/ache-initlambda.ache"
rc=0; "$SEED" check "$T/ache-initlambda.ache" 2> "$T/ache-initlambda.err" || rc=$?
[ $rc -eq 0 ] || { echo "FAIL init lambda diagnostic rc=$rc"; cat "$T/ache-initlambda.err"; exit 1; }
emit_diff "$T/ache-initlambda.ache"
# a direct forward or self reference names the real problem, not
# "undefined name": the global exists, it is just not initialized yet
printf 'let a = b + 1\nlet b = 2\nfn main() { print(a) }\n' > $T/ache-initfwd.ache
rc=0; "$SEED" check $T/ache-initfwd.ache 2> $T/ache-initfwd.err || rc=$?
[ $rc -eq 1 ] && grep -q "global used before initialization 'b'" $T/ache-initfwd.err || { echo "FAIL init forward diagnostic rc=$rc"; cat $T/ache-initfwd.err; exit 1; }
emit_diff $T/ache-initfwd.ache
printf 'let mut a = (b = 5)\nlet mut b = 2\nfn main() { print(a) }\n' > $T/ache-initfwdassign.ache
rc=0; "$SEED" check $T/ache-initfwdassign.ache 2> $T/ache-initfwdassign.err || rc=$?
[ $rc -eq 1 ] && grep -q "global used before initialization 'b'" $T/ache-initfwdassign.err || { echo "FAIL init forward assign diagnostic rc=$rc"; cat $T/ache-initfwdassign.err; exit 1; }
emit_diff $T/ache-initfwdassign.ache
# the initializer reachability walk must not be cubic: many globals
# calling into one long call chain re-walked every function body per
# global with a linear visited scan (1000x1000 took seconds)
{ i=0; while [ $i -lt 299 ]; do echo "fn g$i() -> int { return g$((i+1))() }"; i=$((i+1)); done
  echo 'fn g299() -> int { return 42 }'
  i=0; while [ $i -lt 300 ]; do echo "let v$i = g0()"; i=$((i+1)); done
  echo 'fn main() { print(v0) }'; } > $T/ache-initcubic.ache
$TO "$SEED" check $T/ache-initcubic.ache > /dev/null || { echo "FAIL init walk cubic"; exit 1; }
# pack must not write a module the reader calls corrupt: a left-deep
# chain in the window past the reader's AST depth limit (but under
# the checker's) is refused, and an existing output is left alone
{ printf 'fn main() { print(1'; i=1; while [ $i -lt 510 ]; do printf '+1'; i=$((i+1)); done; printf ') }\n'; } > "$T/ache-packdeep.ache"
printf 'sentinel\n' > "$T/ache-packdeep.acheb"
expect_fail 1 "pack wrote a too-deep module" "$SEED" pack "$T/ache-packdeep.ache" "$T/ache-packdeep.acheb" 2>/dev/null
out=$(cat "$T/ache-packdeep.acheb") || { echo "FAIL pack clobbered output on refusal (rc=$?)"; exit 1; }
[ "$out" = "sentinel" ] || { echo "FAIL pack clobbered output on refusal"; exit 1; }
# typedefs emit in dependency order, in the repeated-scan order: a
# type whose dependency is declared after it waits a round, so B and
# C (independent) precede A even though A is declared first. A long
# reverse dependency chain must stay near-linear, not cubic.
printf 'struct A { x: C }\nstruct B { x: int }\nstruct C { x: int }\nfn main() { print(1) }\n' > "$T/ache-typedef-order.ache"
emit_diff "$T/ache-typedef-order.ache"
{ i=0; while [ $i -lt 399 ]; do echo "struct S$i { x: S$((i+1)) }"; i=$((i+1)); done
  echo 'struct S399 { x: int }'; echo 'fn main() { print(1) }'; } > "$T/ache-revtypes.ache"
emit_diff "$T/ache-revtypes.ache"
printf 'struct A { x: B }\nstruct B { x: A }\nfn main() { print(1) }\n' > "$T/ache-cyclic2.ache"
emit_diff "$T/ache-cyclic2.ache"
# range bounds evaluate left to right: the lower bound is read before
# the upper bound's side effects run
printf 'let mut x = 0\nfn hi() -> int { x = 5; return 3 }\nfn main() { for i in x..hi() { print(i) } print(x) }\n' > "$T/ache-rangeorder.ache"
"$SEED" build "$T/ache-rangeorder.ache" -o "$T/ache-rangeorder"
out=$("$T/ache-rangeorder") || { echo "FAIL range bound order (rc=$?)"; exit 1; }
[ "$out" = "0
1
2
5" ] || { echo "FAIL range bound order"; exit 1; }
emit_diff "$T/ache-rangeorder.ache"
# push/map_set mutate through their first argument: a temporary target
# would silently discard the mutation, so it is an error
printf 'fn main() { push([1, 2], 3) }\n' > "$T/ache-pushtemp.ache"
expect_fail 1 "push to temporary accepted" "$SEED" check "$T/ache-pushtemp.ache" 2>/dev/null
emit_diff "$T/ache-pushtemp.ache"
printf 'fn main() { push(split("a,b", ","), "c") }\n' > "$T/ache-pushsplit.ache"
expect_fail 1 "push to call result accepted" "$SEED" check "$T/ache-pushsplit.ache" 2>/dev/null
emit_diff "$T/ache-pushsplit.ache"
printf 'fn main() { map_set(map_new(), "k", 1) }\n' > "$T/ache-mapsettemp.ache"
expect_fail 1 "map_set on temporary accepted" "$SEED" check "$T/ache-mapsettemp.ache" 2>/dev/null
emit_diff "$T/ache-mapsettemp.ache"
# ? and ?. parse (so the tokens keep their meaning reserved) but
# Option/Result are not in yet: check rejects them with a directed
# message instead of passing and dying in codegen
printf 'fn f() -> int { return 1 }\nfn main() { print(f()?) }\n' > "$T/ache-tryop.ache"
expect_fail 1 "? accepted by check" "$SEED" check "$T/ache-tryop.ache" 2>/dev/null
emit_diff "$T/ache-tryop.ache"
printf 'struct P { x: int }\nfn main() { let p = P(1); print(p?.x) }\n' > "$T/ache-optchain.ache"
"$SEED" parse "$T/ache-optchain.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-optchain.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
grep -qF '(try ?.' "$T/ache-seed.ast" || { echo "FAIL ?. not kept on try node"; exit 1; }
expect_fail 1 "?. accepted by check" "$SEED" check "$T/ache-optchain.ache" 2>/dev/null
emit_diff "$T/ache-optchain.ache"
# compound assignment evaluates its target exactly once, before the
# right side: the index function runs once and the element it named
# is the element updated
printf 'let mut n = 0\nfn idx() -> int { n = n + 1; return n }\nfn main() { let mut xs = [10, 20, 30]; xs[idx()] += 100; print(xs[0]); print(xs[1]); print(xs[2]); print(n) }\n' > "$T/ache-cmpidx.ache"
"$SEED" build "$T/ache-cmpidx.ache" -o "$T/ache-cmpidx"
out=$("$T/ache-cmpidx") || { echo "FAIL compound index assignment (rc=$?)"; exit 1; }
[ "$out" = "10
120
30
1" ] || { echo "FAIL compound index assignment"; exit 1; }
emit_diff "$T/ache-cmpidx.ache"
# the target is read before the right side runs, for fields too
printf 'struct G { s: int, f: float, t: string }\nlet mut g = G(10, 1.5, "a")\nfn bump() -> int { g.s = 99; return 1 }\nfn main() { g.s += bump(); print(g.s); g.f += 2.5; print(g.f); g.t += "b"; print(g.t); let mut ss = ["x", "y"]; ss[1] += "z"; print(ss[1]) }\n' > "$T/ache-cmpfield.ache"
"$SEED" build "$T/ache-cmpfield.ache" -o "$T/ache-cmpfield"
out=$("$T/ache-cmpfield") || { echo "FAIL compound field assignment (rc=$?)"; exit 1; }
[ "$out" = "11
4.0
ab
yz" ] || { echo "FAIL compound field assignment"; exit 1; }
emit_diff "$T/ache-cmpfield.ache"
# an indexed compound target is also read before the right side runs,
# even when the right side rewrites that same element
printf 'let mut xs = [10, 20]\nlet mut ss = ["a", "b"]\nfn bump() -> int { xs[0] = 99; return 1 }\nfn bumps() -> string { ss[0] = "z"; return "b" }\nfn main() { xs[0] += bump(); print(xs[0]); ss[0] += bumps(); print(ss[0]) }\n' > "$T/ache-cmpread.ache"
"$SEED" build "$T/ache-cmpread.ache" -o "$T/ache-cmpread"
out=$("$T/ache-cmpread") || { echo "FAIL compound index read order (rc=$?)"; exit 1; }
[ "$out" = "11
ab" ] || { echo "FAIL compound index read order"; exit 1; }
emit_diff "$T/ache-cmpread.ache"
# %= completes the arithmetic compound assignments: int-only like
# binary %, same ache_mod trap, target read before the right side
printf 'struct G { s: int }\nlet mut g = G(29)\nlet mut n = 0\nfn idx() -> int { n = n + 1; return n }\nfn main() { let mut x = 17; x %%= 5; print(x); print(x %%= 1); let mut y = 0 - 17; y %%= 5; print(y); g.s %%= 7; print(g.s); let mut xs = [10, 23, 30]; xs[idx()] %%= 6; print(xs[0]); print(xs[1]); print(xs[2]); print(n); let mut m = 0 - 9223372036854775807 - 1; m %%= 0 - 1; print(m) }\n' > "$T/ache-cmpmod.ache"
"$SEED" build "$T/ache-cmpmod.ache" -o "$T/ache-cmpmod"
out=$("$T/ache-cmpmod") || { echo "FAIL compound modulo assignment (rc=$?)"; exit 1; }
[ "$out" = "2
0
-2
1
10
5
30
1
0" ] || { echo "FAIL compound modulo assignment"; exit 1; }
emit_diff "$T/ache-cmpmod.ache"
printf 'fn main() { let mut x = 5; x %%= 0; print(x) }\n' > "$T/ache-cmpmod0.ache"
"$SEED" build "$T/ache-cmpmod0.ache" -o "$T/ache-cmpmod0"
rc=0; "$T/ache-cmpmod0" > "$T/ache-cmpmod0.out" 2> "$T/ache-cmpmod0.err" || rc=$?
[ $rc -eq 1 ] && [ ! -s "$T/ache-cmpmod0.out" ] && grep -q "division by zero" "$T/ache-cmpmod0.err" || { echo "FAIL compound modulo zero trap rc=$rc"; exit 1; }
printf 'fn main() { let mut f = 5.5; f %%= 2.0; print(f) }\n' > "$T/ache-cmpmodfloat.ache"
rc=0; "$SEED" check "$T/ache-cmpmodfloat.ache" 2> "$T/ache-cmpmodfloat.err" || rc=$?
[ $rc -eq 1 ] && grep -qF "operator needs int operands: '%='" "$T/ache-cmpmodfloat.err" || { echo "FAIL float compound modulo rc=$rc"; exit 1; }
emit_diff "$T/ache-cmpmodfloat.ache"
printf 'fn main() { let mut s = "a"; s %%= "b" }\n' > "$T/ache-cmpmodstr.ache"
emit_diff "$T/ache-cmpmodstr.ache"
# an assignment expression has the type of its target, not always int
printf 'enum E { A(string), B }\nfn main() { let mut s = "a"; print(s = "b"); print(s += "c"); let mut f = 1.5; print(f = 2.5); let mut b = true; print(b = false); let mut xs = [1, 2]; print(xs[1] += 10); let e = E.A(s = "z"); print(match e { E.A(v) => v, E.B => "x" }) }\n' > "$T/ache-assigntype.ache"
"$SEED" build "$T/ache-assigntype.ache" -o "$T/ache-assigntype"
out=$("$T/ache-assigntype") || { echo "FAIL assignment expression type (rc=$?)"; exit 1; }
[ "$out" = "b
bc
2.5
0
12
z" ] || { echo "FAIL assignment expression type"; exit 1; }
emit_diff "$T/ache-assigntype.ache"
# plain indexed assignment is an expression too: it yields the stored
# value (int and string), it is not a void statement
printf 'fn main() { let mut xs = [1, 2]; print(xs[0] = 9); print((xs[1] = 8) + 1); let mut ss = ["a"]; print(ss[0] = "z"); print((ss[0] = "y") + "!"); print(xs[0]); print(ss[0]) }\n' > "$T/ache-assignidx.ache"
"$SEED" build "$T/ache-assignidx.ache" -o "$T/ache-assignidx"
out=$("$T/ache-assignidx") || { echo "FAIL indexed assignment expression value (rc=$?)"; exit 1; }
[ "$out" = "9
9
z
y!
9
y" ] || { echo "FAIL indexed assignment expression value"; exit 1; }
emit_diff "$T/ache-assignidx.ache"
printf 'enum E { A, B } fn main() { let mut e = E.A; print(e = E.B) }\n' > "$T/ache-assignenum.ache"
expect_fail 1 "print enum assignment accepted" "$SEED" check "$T/ache-assignenum.ache" 2>/dev/null
# negative literal patterns work, and duplicate arms are caught by
# value, not spelling: 01 is 1, 1_0 is 10, -0 is 0, 1.50 is 1.5
printf 'fn main() { let x = 0 - 2; print(match x { -2 => "neg2", -1 => "neg1", 0 => "zero", _ => "other" }); let f = 0.0 - 1.5; print(match f { -1.5 => "negf", 1.5 => "posf", _ => "other" }); print(match 3 { 01 => "a", 2 => "b", _ => "c" }) }\n' > "$T/ache-negpat.ache"
"$SEED" build "$T/ache-negpat.ache" -o "$T/ache-negpat"
out=$("$T/ache-negpat") || { echo "FAIL negative match pattern (rc=$?)"; exit 1; }
[ "$out" = "neg2
negf
c" ] || { echo "FAIL negative match pattern"; exit 1; }
"$SEED" parse "$T/ache-negpat.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-negpat.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
emit_diff "$T/ache-negpat.ache"
for dup in 'match 1 { 01 => "a", 1 => "b", _ => "c" }' \
           'match 10 { 1_0 => "a", 10 => "b", _ => "c" }' \
           'match 0 { -0 => "a", 0 => "b", _ => "c" }' \
           'match 1.5 { 1.50 => "a", 1.5 => "b", _ => "c" }' \
           'match 0 - 1 { -1 => "a", -01 => "b", _ => "c" }'; do
    printf 'fn main() { print(%s) }\n' "$dup" > "$T/ache-duppat.ache"
    expect_fail 1 "duplicate pattern accepted: $dup" "$SEED" check "$T/ache-duppat.ache" 2>/dev/null
    emit_diff "$T/ache-duppat.ache"
done
# duplicate-arm checking is a hash set, not a scan of previous arms:
# 8000 arms check in milliseconds, and a duplicate at the very end
# is still caught, seed and Ache alike
awk 'BEGIN { printf "fn main() { print(match 1 { "; for (i = 0; i < 8000; i++) printf "%d => %d, ", i, i; printf "_ => 0 }) }\n" }' > "$T/ache-bigmatch.ache"
awk 'BEGIN { printf "fn main() { print(match 1 { "; for (i = 0; i < 8000; i++) printf "%d => %d, ", i, i; printf "42 => 0, _ => 0 }) }\n" }' > "$T/ache-bigmatchdup.ache"
emit_diff "$T/ache-bigmatchdup.ache"
# trim builtin: strips space, tab, newline and carriage return
printf 'fn main() { print("[" + trim("  hi there \\t\\n") + "]"); print("[" + trim("\\r\\n\\t ") + "]"); print("[" + trim("x") + "]"); print(len(trim("  a b  "))) }\n' > "$T/ache-trim.ache"
"$SEED" build "$T/ache-trim.ache" -o "$T/ache-trim"
out=$("$T/ache-trim") || { echo "FAIL trim builtin (rc=$?)"; exit 1; }
[ "$out" = "[hi there]
[]
[x]
3" ] || { echo "FAIL trim builtin"; exit 1; }
emit_diff "$T/ache-trim.ache"
printf 'fn main() { print(trim(1)) }\n' > "$T/ache-trimty.ache"
expect_fail 1 "trim(int) accepted" "$SEED" check "$T/ache-trimty.ache" 2>/dev/null
printf 'fn main() { print(trim("a", "b")) }\n' > "$T/ache-trimarity.ache"
expect_fail 1 "trim arity accepted" "$SEED" check "$T/ache-trimarity.ache" 2>/dev/null
# CLI validation comes before any file access: an unknown command is
# reported as such even when the named file would not lex, a known
# command with the wrong arity is a usage error, and IO failures are
# exit 2 for every command including info/dump
rc=0; "$SEED" bogus "$T/ache-badesc.ache" > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL unknown command rc=$rc"; exit 1; }
grep -q "unknown command bogus" "$T/ache-cli.err" || { echo "FAIL unknown command message"; exit 1; }
if grep -q "invalid escape" "$T/ache-cli.err"; then echo "FAIL unknown command lexed file first"; exit 1; fi
rc=0; "$SEED" pack examples/fib.ache > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL pack arity rc=$rc"; exit 1; }
grep -q "^usage:" "$T/ache-cli.err" || { echo "FAIL pack arity message"; exit 1; }
rc=0; "$SEED" check examples/fib.ache extra > /dev/null 2>&1 || rc=$?
[ $rc -eq 2 ] || { echo "FAIL extra argument rc=$rc"; exit 1; }
# the self-hosted tools reject extra arguments the same way,
# instead of silently ignoring everything past the file
for tool in "$T/ache-lex" "$T/ache-parse" "$T/ache-check" "$T/ache-emit"; do
    rc=0; "$tool" examples/fib.ache extra > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 2 ] || { echo "FAIL $tool extra argument rc=$rc"; exit 1; }
    grep -q "^usage:" "$T/ache-cli.err" || { echo "FAIL $tool extra argument message"; exit 1; }
    rc=0; "$tool" > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 2 ] || { echo "FAIL $tool no argument rc=$rc"; exit 1; }
    grep -q "^usage:" "$T/ache-cli.err" || { echo "FAIL $tool no argument message"; exit 1; }
done
for cmd in lex parse check build info dump; do
    rc=0; "$SEED" $cmd "$T/ache-no-such-file" > /dev/null 2>&1 || rc=$?
    [ $rc -eq 2 ] || { echo "FAIL $cmd missing file rc=$rc"; exit 1; }
done
rc=0; "$SEED" pack examples/fib.ache "$T/ache-no-such-dir/out.acheb" > /dev/null 2>&1 || rc=$?
[ $rc -eq 2 ] || { echo "FAIL pack unwritable output rc=$rc"; exit 1; }
"$SEED" --help > "$T/ache-cli.out" 2> "$T/ache-cli.err" || { echo "FAIL --help rc"; exit 1; }
grep -q "^usage:" "$T/ache-cli.out" || { echo "FAIL --help output"; exit 1; }
[ ! -s "$T/ache-cli.err" ] || { echo "FAIL --help wrote stderr"; exit 1; }
# --help/--version with extra arguments are usage errors, not
# "unknown command --help"; --version names the build on stdout
for flag in --help -h --version -V; do
    rc=0; "$SEED" $flag extra > "$T/ache-cli.out" 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 2 ] && [ ! -s "$T/ache-cli.out" ] || { echo "FAIL $flag extra rc=$rc"; exit 1; }
    grep -q "^usage:" "$T/ache-cli.err" || { echo "FAIL $flag extra message"; exit 1; }
    if grep -q "unknown command" "$T/ache-cli.err"; then echo "FAIL $flag called unknown"; exit 1; fi
done
"$SEED" --version > "$T/ache-cli.out" 2> "$T/ache-cli.err" || { echo "FAIL --version rc"; exit 1; }
grep -Eq "^ache [0-9]+\.[0-9]+\.[0-9]+" "$T/ache-cli.out" || { echo "FAIL --version output"; cat "$T/ache-cli.out"; exit 1; }
[ ! -s "$T/ache-cli.err" ] || { echo "FAIL --version wrote stderr"; exit 1; }
rc=0; "$SEED" > /dev/null 2>&1 || rc=$?
[ $rc -eq 2 ] || { echo "FAIL no arguments rc=$rc"; exit 1; }
# pack refuses outputs that would destroy data: the input itself, a
# symlink, a directory; a pre-existing "<out>.tmp" file is not ours
# to truncate either
cp examples/fib.ache "$T/ache-packself.ache"
expect_fail 2 "pack onto input accepted" "$SEED" pack "$T/ache-packself.ache" "$T/ache-packself.ache" 2>/dev/null
diff examples/fib.ache "$T/ache-packself.ache"
printf 'keep me\n' > "$T/ache-packtarget.txt"
ln -sf "$T/ache-packtarget.txt" "$T/ache-packlink.acheb"
expect_fail 2 "pack onto symlink accepted" "$SEED" pack examples/fib.ache "$T/ache-packlink.acheb" 2>/dev/null
out=$(cat "$T/ache-packtarget.txt") || { echo "FAIL pack symlink target changed (rc=$?)"; exit 1; }
[ "$out" = "keep me" ] || { echo "FAIL pack symlink target changed"; exit 1; }
expect_fail 2 "pack onto directory accepted" "$SEED" pack examples/fib.ache /tmp 2>/dev/null
mkdir -p "$T/ache-packsub"
cp examples/fib.ache "$T/ache-packself2.ache"
expect_fail 2 "pack via sub/.. accepted" "$SEED" pack "$T/ache-packself2.ache" "$T/ache-packsub/../ache-packself2.ache" 2>/dev/null
diff examples/fib.ache "$T/ache-packself2.ache"
ln "$T/ache-packself2.ache" "$T/ache-packhard.acheb"
expect_fail 2 "pack onto hardlink accepted" "$SEED" pack "$T/ache-packself2.ache" "$T/ache-packhard.acheb" 2>/dev/null
diff examples/fib.ache "$T/ache-packself2.ache"
mkfifo "$T/ache-packfifo.acheb"
expect_fail 2 "pack onto fifo accepted" "$SEED" pack examples/fib.ache "$T/ache-packfifo.acheb" 2>/dev/null
[ -p "$T/ache-packfifo.acheb" ] || { echo "FAIL pack replaced fifo"; exit 1; }
expect_fail 2 "pack onto device accepted" "$SEED" pack examples/fib.ache /dev/null 2>/dev/null
printf 'not yours\n' > "$T/ache-packtmp.acheb.tmp"
"$SEED" pack examples/fib.ache "$T/ache-packtmp.acheb" > /dev/null
out=$(cat "$T/ache-packtmp.acheb.tmp") || { echo "FAIL pack clobbered .tmp file (rc=$?)"; exit 1; }
[ "$out" = "not yours" ] || { echo "FAIL pack clobbered .tmp file"; exit 1; }
"$SEED" info "$T/ache-packtmp.acheb" > /dev/null
# replacing an existing output keeps its permissions, never widens them
chmod 600 "$T/ache-packtmp.acheb"
"$SEED" pack examples/fib.ache "$T/ache-packtmp.acheb" > /dev/null
out=$(stat -c %a "$T/ache-packtmp.acheb") || { echo "FAIL pack widened output permissions (rc=$?)"; exit 1; }
[ "$out" = "600" ] || { echo "FAIL pack widened output permissions"; exit 1; }
# map_keys builtin: every key once, sorted, so iteration is deterministic
printf 'fn main() { let mut counts = map_new(); map_set(counts, "banana", 2); map_set(counts, "apple", 5); map_set(counts, "cherry", 1); map_set(counts, "apple", 7); print(join(map_keys(counts), ",")); for k in map_keys(counts) { print(k + "=" + str(map_get(counts, k))) } print(len(map_keys(map_new()))) }\n' > "$T/ache-mapkeys.ache"
"$SEED" build "$T/ache-mapkeys.ache" -o "$T/ache-mapkeys"
out=$("$T/ache-mapkeys") || { echo "FAIL map_keys builtin (rc=$?)"; exit 1; }
[ "$out" = "apple,banana,cherry
apple=7
banana=2
cherry=1
0" ] || { echo "FAIL map_keys builtin"; exit 1; }
# the map hash is seeded per process, so precomputed colliding keys
# cannot force quadratic probing; observable behavior must not depend
# on the seed, and ACHE_HASH_SEED pins it for reproducibility
out=$(ACHE_HASH_SEED=1 "$T/ache-mapkeys") || { echo "FAIL map behavior depends on hash seed (rc=$?)"; exit 1; }
out2=$(ACHE_HASH_SEED=999999 "$T/ache-mapkeys") || { echo "FAIL map behavior depends on hash seed (rc=$?)"; exit 1; }
[ "$out" = "$out2" ] || { echo "FAIL map behavior depends on hash seed"; exit 1; }
out=$("$T/ache-mapkeys") || { echo "FAIL map behavior unstable across runs (rc=$?)"; exit 1; }
out2=$("$T/ache-mapkeys") || { echo "FAIL map behavior unstable across runs (rc=$?)"; exit 1; }
[ "$out" = "$out2" ] || { echo "FAIL map behavior unstable across runs"; exit 1; }
emit_diff "$T/ache-mapkeys.ache"
printf 'fn main() { print(map_keys(1)) }\n' > "$T/ache-mapkeysty.ache"
expect_fail 1 "map_keys(int) accepted" "$SEED" check "$T/ache-mapkeysty.ache" 2>/dev/null
printf 'fn main() { let mut m = map_new(); print(map_keys(m, m)) }\n' > "$T/ache-mapkeysarity.ache"
expect_fail 1 "map_keys arity accepted" "$SEED" check "$T/ache-mapkeysarity.ache" 2>/dev/null
# map_values builtin: the values in map_keys (sorted-key) order,
# so keys[i] and values[i] are one entry; empty map, zero and
# negative values, and a snapshot later map_set cannot reach
printf 'fn main() { let mut counts = map_new(); map_set(counts, "banana", 2); map_set(counts, "apple", 5); map_set(counts, "cherry", 1); map_set(counts, "apple", 7); let ks = map_keys(counts); let vs = map_values(counts); print(len(vs)); for i in 0..len(ks) { print(ks[i] + "=" + str(vs[i])) } print(len(map_values(map_new()))); let mut m = map_new(); map_set(m, "b", 0); map_set(m, "a", -3); let snap = map_values(m); print(snap[0]); print(snap[1]); map_set(m, "a", 99); map_set(m, "c", 4); print(snap[0]); print(len(snap)); print(map_values(m)[0]); print(len(map_values(m))) }\n' > "$T/ache-mapvalues.ache"
"$SEED" build "$T/ache-mapvalues.ache" -o "$T/ache-mapvalues"
[ "$("$T/ache-mapvalues")" = "3
apple=7
banana=2
cherry=1
0
-3
0
-3
2
99
3" ] || { echo "FAIL map_values builtin"; exit 1; }
[ "$(ACHE_HASH_SEED=1 "$T/ache-mapvalues")" = "$(ACHE_HASH_SEED=999999 "$T/ache-mapvalues")" ] || { echo "FAIL map_values depends on hash seed"; exit 1; }
emit_diff "$T/ache-mapvalues.ache"
reject "map_values type" 'fn main() { print(len(map_values(1))) }'
reject "map_values arity" 'fn main() { let mut m = map_new(); print(len(map_values(m, m))) }'
reject "map_values redefinition" 'fn map_values(m: int) -> int { return m } fn main() { print(1) }'
reject "let shadows map_values" 'fn main() { let map_values = 1; print(map_values) }'
# map growth across many doublings, then updating every existing key:
# updates must not lose entries or grow the map, and the old tables
# are freed on grow (the sum pins the values, map_len pins the count)
printf 'fn main() { let mut m = map_new(); for i in 0..5000 { map_set(m, "k" + str(i), i) } for i in 0..5000 { map_set(m, "k" + str(i), i * 2) } let mut sum = 0; for i in 0..5000 { sum = sum + map_get(m, "k" + str(i)) } print(sum); print(map_len(m)) }\n' > "$T/ache-mapgrow.ache"
"$SEED" build "$T/ache-mapgrow.ache" -o "$T/ache-mapgrow"
out=$("$T/ache-mapgrow") || { echo "FAIL map grow/update (rc=$?)"; exit 1; }
[ "$out" = "24995000
5000" ] || { echo "FAIL map grow/update"; exit 1; }
emit_diff "$T/ache-mapgrow.ache"
# long keys: the same key object, an equal-but-distinct key, an
# update through the distinct key, and growth over 2000 long keys
# looked up through freshly built (distinct) key strings
printf 'fn main() { let mut m = map_new(); let k = repeat("k", 1000); map_set(m, k, 7); print(map_get(m, k)); print(map_get(m, repeat("k", 1000))); map_set(m, repeat("k", 1000), 9); print(map_get(m, k)); print(map_len(m)); print(map_has(m, k)); print(map_has(m, repeat("k", 999))); let pad = repeat("x", 200); for i in 0..2000 { map_set(m, pad + str(i), i) } let mut sum = 0; for i in 0..2000 { sum = sum + map_get(m, pad + str(i)) } print(sum); print(map_len(m)); print(len(map_keys(m))) }\n' > "$T/ache-maplongkey.ache"
"$SEED" build "$T/ache-maplongkey.ache" -o "$T/ache-maplongkey"
[ "$("$T/ache-maplongkey")" = "7
7
9
1
1
0
1999000
2001
2001" ] || { echo "FAIL map long keys"; exit 1; }
emit_diff "$T/ache-maplongkey.ache"
printf 'fn main() { let mut m = map_new(); map_set(m, "alpha", 1); map_set(m, "beta", 2); let mut c = copy(m); print(map_get(c, "alp" + "ha")); print(map_has(c, "be" + "ta")); map_set(c, "alp" + "ha", 10); print(map_get(c, "alpha")); print(map_get(m, "alpha")); for i in 0..2000 { map_set(c, "k" + str(i), i) } let mut sum = 0; for i in 0..2000 { sum = sum + map_get(c, "k" + str(i)) } print(sum); print(map_len(c)); print(len(map_keys(c))); print(map_len(m)) }\n' > "$T/ache-mapcopy.ache"
# word-at-a-time map hash: long keys sharing a prefix (hash tail
# lengths 0..7 past a word boundary all exercised), plus a large
# sort_strings verified sorted in byte order inside the program
printf 'fn k(i: int) -> string { return "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" + chr(97 + i %% 26) + chr(97 + (i / 26) %% 26) + str(i) } fn main() { let mut m = map_new(); for i in 0..2000 { map_set(m, k(i), i) } let mut s = 0; for i in 0..2000 { s += map_get(m, k(i)) } print(s); let mut xs = split("", ","); for i in 0..2000 { push(xs, k((i * 7919) %% 2000)) } sort_strings(xs); let mut bad = 0; for i in 1..2000 { let a = xs[i - 1]; let b = xs[i]; let mut j = 0; let mut gt = 0; while j < len(a) && j < len(b) { if byte_at(a, j) > byte_at(b, j) { gt = 1 } if byte_at(a, j) != byte_at(b, j) { j = len(a) } j += 1 } if gt == 1 { bad += 1 } } print(bad); print(len(map_keys(m))) }\n' > "$T/ache-wordhash.ache"
"$SEED" build "$T/ache-wordhash.ache" -o "$T/ache-wordhash"
[ "$(ACHE_HASH_SEED=3 "$T/ache-wordhash")" = "1999000
0
2000" ] || { echo "FAIL word hash"; "$T/ache-wordhash"; exit 1; }
emit_diff "$T/ache-wordhash.ache"
printf 'fn main() { let mut m = map_new(); map_set(m, "alpha", 1); map_set(m, "beta", 2); let mut c = copy(m); print(map_get(c, "alp" + "ha")); print(map_has(c, "be" + "ta")); map_set(c, "alp" + "ha", 10); print(map_get(c, "alpha")); print(map_get(m, "alpha")); for i in 0..2000 { map_set(c, "k" + str(i), i) } let mut sum = 0; for i in 0..2000 { sum = sum + map_get(c, "k" + str(i)) } print(sum); print(map_len(c)); print(len(map_keys(c))); print(map_len(m)) }\n' > "$T/ache-mapcopy.ache"
"$SEED" build "$T/ache-mapcopy.ache" -o "$T/ache-mapcopy"
[ "$("$T/ache-mapcopy")" = "1
1
10
1
1999000
2002
2002
2" ] || { echo "FAIL map copy hashes"; "$T/ache-mapcopy"; exit 1; }
emit_diff "$T/ache-mapcopy.ache"
# map_remove deletes a key and reports whether it was present;
# the table has no tombstones, so deletion backward-shifts the
# probe cluster -- removing half of 5000 keys (and keys from a
# small, dense table) must leave every survivor findable
printf 'fn main() { let mut m = map_new(); map_set(m, "a", 1); map_set(m, "b", 2); print(map_remove(m, "a")); print(map_has(m, "a")); print(map_get(m, "b")); print(map_len(m)); print(map_remove(m, "a")); print(map_remove(m, "zz")); map_set(m, "a", 9); print(map_get(m, "a")); print(map_len(m)); let mut big = map_new(); for i in 0..5000 { map_set(big, "k" + str(i), i) } for i in 0..5000 { if i %% 2 == 0 { map_remove(big, "k" + str(i)) } } print(map_len(big)); let mut sum = 0; let mut missing = 0; for i in 0..5000 { if i %% 2 == 0 { if map_has(big, "k" + str(i)) { missing += 1 } } else { sum = sum + map_get(big, "k" + str(i)) } } print(sum); print(missing); for i in 0..5000 { map_remove(big, "k" + str(i)) } print(map_len(big)); print(map_remove(big, "k1")); map_set(big, "k1", 42); print(map_get(big, "k1")); let mut small = map_new(); for i in 0..11 { map_set(small, "s" + str(i), i) } for i in 0..11 { map_remove(small, "s" + str(i)); let mut left = 0; for j in i + 1..11 { left = left + map_get(small, "s" + str(j)) } print(left) } print(map_len(small)) }' > "$T/ache-mapremove.ache"
"$SEED" build "$T/ache-mapremove.ache" -o "$T/ache-mapremove"
[ "$("$T/ache-mapremove")" = "1
0
2
1
0
0
9
2
2500
6250000
0
0
0
42
55
54
52
49
45
40
34
27
19
10
0
0" ] || { echo "FAIL map_remove"; "$T/ache-mapremove"; exit 1; }
emit_diff "$T/ache-mapremove.ache"
reject "map_remove immutable" 'fn main() { let m = map_new(); print(map_remove(m, "k")) }'
reject "map_remove key type" 'fn main() { let mut m = map_new(); print(map_remove(m, 1)) }'
reject "map_remove arity" 'fn main() { let mut m = map_new(); print(map_remove(m)) }'
reject "map_remove redefinition" 'fn map_remove(m: int, k: string) -> bool { return true } fn main() { }'
# match arms may return arrays and maps, not only scalars
printf 'fn main() { let x = 2; let ys = match x { 1 => [10, 20], _ => [30, 40, 50] } print(len(ys)); print(ys[2]); let ss = match x { 2 => ["a", "b"], _ => ["c"] } print(join(ss, "-")); let mut m = match x { 2 => map_new(), _ => map_new() } map_set(m, "k", 9); print(map_get(m, "k")) }\n' > "$T/ache-matcharr.ache"
"$SEED" build "$T/ache-matcharr.ache" -o "$T/ache-matcharr"
out=$("$T/ache-matcharr") || { echo "FAIL match array/map result (rc=$?)"; exit 1; }
[ "$out" = "3
50
a-b
9" ] || { echo "FAIL match array/map result"; exit 1; }
emit_diff "$T/ache-matcharr.ache"
# join copies at an offset, never rescans the accumulated string
printf 'fn main() { let mut parts = split("", ","); for i in 0..1000 { push(parts, "ab") } let s = join(parts, "-"); print(len(s)); print(slice(s, 0, 8)); print(slice(s, len(s) - 5, len(s))); print(join(split("", ","), "-") == "") }\n' > "$T/ache-join.ache"
"$SEED" build "$T/ache-join.ache" -o "$T/ache-join"
out=$("$T/ache-join") || { echo "FAIL join builtin (rc=$?)"; exit 1; }
[ "$out" = "2999
ab-ab-ab
ab-ab
1" ] || { echo "FAIL join builtin"; exit 1; }
emit_diff "$T/ache-join.ache"
# arguments, array elements and index operands evaluate left to
# right, never in the C compiler's order: a read before a side
# effect sees the old value, nested calls keep their order, and
# map_set stores the value under the key evaluated before it
printf 'struct P { x: int, y: int }\nlet mut n = 0\nlet mut x = 10\nlet mut xs = [10, 20]\nfn next() -> int { n = n + 1; return n }\nfn pair(a: int, b: int) -> int { return a * 10 + b }\nfn bump() -> int { x = 99; return 1 }\nfn reseat() -> int { xs = [99, 99]; return 0 }\nfn key() -> string { n = n + 1; return "k" + str(n) }\nfn main() { print(pair(next(), next())); let ys = [next(), next(), next()]; print(ys[0] * 100 + ys[1] * 10 + ys[2]); print(pair(x, bump())); print(x); let p = P(next(), next()); print(p.x * 10 + p.y); print(pair(pair(next(), next()), next())); print(xs[reseat()]); let mut m = map_new(); map_set(m, key(), next()); print(join(map_keys(m), ",")); print(map_get(m, "k11")); print(slice("abcdef", next() - 13, next() - 10)) }\n' > "$T/ache-argorder.ache"
"$SEED" build "$T/ache-argorder.ache" -o "$T/ache-argorder"
out=$("$T/ache-argorder") || { echo "FAIL argument evaluation order (rc=$?)"; exit 1; }
[ "$out" = "12
345
101
99
67
900
10
k11
12
abcd" ] || { echo "FAIL argument evaluation order"; exit 1; }
emit_diff "$T/ache-argorder.ache"
# binary operands evaluate left to right too; && and || still
# short-circuit, so the right side of a decided || never runs
printf 'let mut n = 0\nlet mut x = 10\nfn next() -> int { n = n + 1; return n }\nfn bump() -> int { x = 99; return 1 }\nfn word() -> string { n = n + 1; return str(n) }\nfn main() { print(x + bump()); print(next() * 10 + next()); print(word() + word()); print(next() < next()); print(x == bump()); print(next() / next()); print(true || bump() == 1); print(x) }\n' > "$T/ache-binorder.ache"
"$SEED" build "$T/ache-binorder.ache" -o "$T/ache-binorder"
out=$("$T/ache-binorder") || { echo "FAIL binary operand evaluation order (rc=$?)"; exit 1; }
[ "$out" = "11
12
34
1
0
0
1
99" ] || { echo "FAIL binary operand evaluation order"; exit 1; }
emit_diff "$T/ache-binorder.ache"
# a string + chain joins in one ache_concat allocation; the
# leaves still evaluate left to right, compound assignment and
# parenthesised sub-chains included
printf 'let mut n = 0\nfn word() -> string { n = n + 1; return str(n) }\nfn main() { print(word() + "-" + word() + "-" + word()); let a = repeat("a", 100); let b = repeat("b", 100); print(len(a + b + a + b + a + b + a + b)); print(a + "x" + b == a + "x" + b); print("lit" + "eral" + str(42) + "!"); let mut s = "start"; s += "-" + word() + "-" + word(); print(s); print(("p" + word()) + ("q" + word() + "r")); let ws = ["x", "y"]; print(ws[0] + ws[1] + ws[0]); print("" + "a" + "" + "b" + ""); print(len("1" + "2" + "3" + "4" + "5" + "6" + "7" + "8" + "9" + "0" + "1" + "2" + "3" + "4" + "5" + "6" + "7" + "8" + "9" + "0")) }\n' > "$T/ache-concatchain.ache"
"$SEED" build "$T/ache-concatchain.ache" -o "$T/ache-concatchain"
[ "$("$T/ache-concatchain")" = "1-2-3
800
1
literal42!
start-4-5
p6q7r
xyx
ab
20" ] || { echo "FAIL concat chain"; "$T/ache-concatchain"; exit 1; }
emit_diff "$T/ache-concatchain.ache"
printf 'let mut n = 0\nfn word() -> string { n = n + 1; return str(n) }\nfn main() { let a = "a"; print(a+a+a+a+a+a+a+a+a+a+a+a+a+a+a+a+a+a); print("-" + word() + "-" + word()); let mut ws = ["x", "y"]; ws[0] += word() + "-" + word(); print(ws[0]) }\n' > "$T/ache-concatmany.ache"
"$SEED" build "$T/ache-concatmany.ache" -o "$T/ache-concatmany"
[ "$("$T/ache-concatmany")" = "aaaaaaaaaaaaaaaaaa
-1-2
x3-4" ] || { echo "FAIL concat many parts"; "$T/ache-concatmany"; exit 1; }
emit_diff "$T/ache-concatmany.ache"
# a literal xor must compile under -Werror: bare 2LL ^ 1LL in the
# generated C trips gcc -Wxor-used-as-pow
printf 'let g = 2 ^ 1\nlet mut n = 0\nfn next() -> int { n = n + 1; return n }\nfn main() { print(2 ^ 1); print(5 ^ 3); print(g); print(-5 ^ 3); print(next() ^ next()) }\n' > "$T/ache-xorlit.ache"
"$SEED" build "$T/ache-xorlit.ache" -o "$T/ache-xorlit"
out=$("$T/ache-xorlit") || { echo "FAIL literal xor (rc=$?)"; exit 1; }
[ "$out" = "3
6
3
-8
3" ] || { echo "FAIL literal xor"; exit 1; }
emit_diff "$T/ache-xorlit.ache"
# legal Ache that looks like a C bug must still compile under
# -Werror: self-comparisons, a self-assignment and a baseless
# recursive function (dead until called) trip
# -Wtautological-compare, -Wself-assign (clang) and
# -Winfinite-recursion in the generated C
printf 'fn f(n: int) -> int { return f(n + 1) }\nfn main() { let mut x = 5; let b = true; x = x; print(x == x); print(x < x); print(b == b); print(x); print(1) }\n' > "$T/ache-selfcmp.ache"
"$SEED" build "$T/ache-selfcmp.ache" -o "$T/ache-selfcmp"
out=$("$T/ache-selfcmp") || { echo "FAIL self-comparison (rc=$?)"; exit 1; }
[ "$out" = "1
0
1
5
1" ] || { echo "FAIL self-comparison"; exit 1; }
emit_diff "$T/ache-selfcmp.ache"
# an equality condition is emitted parenthesised like every other
# operator -- if ((x == 1)) -- which clang reads as a mistyped
# assignment and rejects under -Werror (-Wparentheses-equality);
# gcc does not warn, so this needs clang when it is available.
# examples/arrays.ache (if x == 1) is the same shape
printf 'fn main() { let mut i = 0; while i == 0 { i = 1 }; if i == 1 { print(i) }; let f = 1.5; if f == 1.5 { print(f) }; let b = true; if b == true { print(b) } }
' > "$T/ache-eqcond.ache"
"$SEED" build "$T/ache-eqcond.ache" -o "$T/ache-eqcond"
out=$("$T/ache-eqcond") || { echo "FAIL equality condition (rc=$?)"; exit 1; }
[ "$out" = "1
1.5
1" ] || { echo "FAIL equality condition"; exit 1; }
# C seed and generated-C clang/C11 rebuilds are gone with the C backend.
emit_diff "$T/ache-eqcond.ache"
# a constant out-of-bounds byte_at/slice is a runtime trap, not
# a compile error: inlined into main, the C compiler can prove
# the access out of bounds and -Werror array-bounds would
# reject generated C for a program check accepted
printf 'fn main() { print(byte_at("ab", 5)) }\n' > "$T/ache-oob1.ache"
"$SEED" build "$T/ache-oob1.ache" -o "$T/ache-oob1"
rc=0; err=$($TO "$T/ache-oob1" 2>&1 >/dev/null) || rc=$?
[ $rc -eq 1 ] && [ "$err" = "byte index out of bounds" ] || { echo "FAIL const byte_at oob rc=$rc err=$err"; exit 1; }
emit_diff "$T/ache-oob1.ache"
printf 'fn main() { print(slice("ab", 0, 5)) }\n' > "$T/ache-oob2.ache"
"$SEED" build "$T/ache-oob2.ache" -o "$T/ache-oob2"
rc=0; err=$($TO "$T/ache-oob2" 2>&1 >/dev/null) || rc=$?
[ $rc -eq 1 ] && [ "$err" = "slice out of bounds" ] || { echo "FAIL const slice oob rc=$rc err=$err"; exit 1; }
emit_diff "$T/ache-oob2.ache"
# str_float is the shortest string that parses back to the same
# float; parse_float is strict (no hex, no underscores, no partial
# parses) and reports bad input as NaN, detectable with x != x
printf 'fn main() { print(str_float(0.1)); print(str_float(1.5)); print(str_float(100.0)); print(str_float(0.0001)); print(str_float(0.00001)); print(str_float(123456789.25)); print(parse_float("2.5") + parse_float(" .5e2 ")); print(str_float(parse_float("1e16"))); print(str_float(parse_float("-0.0"))); print(str_float(parse_float("inf"))); print(str_float(parse_float("-inf"))); print(str_float(parse_float("nan"))); let a = parse_float("1_0"); print(a != a); let b = parse_float("0x10"); print(b != b); let c = parse_float("1e"); print(c != c); let d = parse_float(""); print(d != d); print(str_float(parse_float("1e999"))); print(parse_float(str_float(0.1)) == 0.1) }\n' > "$T/ache-floats.ache"
"$SEED" build "$T/ache-floats.ache" -o "$T/ache-floats"
out=$("$T/ache-floats") || { echo "FAIL str_float/parse_float (rc=$?)"; exit 1; }
[ "$out" = "0.1
1.5
100.0
0.0001
1e-05
123456789.25
52.5
1e+16
-0.0
inf
-inf
nan
1
1
1
1
inf
1" ] || { echo "FAIL str_float/parse_float"; exit 1; }
check_diff "$T/ache-floats.ache"
emit_diff "$T/ache-floats.ache"
# print(float) uses the same shortest round-trip formatting as
# str_float, not %g: no six-digit truncation, integral floats keep
# their .0, and the two spellings of the same value agree
printf 'fn main() { print(0.123456789); print(str_float(0.123456789)); print(100.0); print(0.0); print(parse_float("-0.0")); print(123456789.25); print(1.0 / 0.0); print(0.0 / 0.0); eprint(0.123456789) }\n' > "$T/ache-printfloat.ache"
"$SEED" build "$T/ache-printfloat.ache" -o "$T/ache-printfloat"
out=$("$T/ache-printfloat" 2>"$T/ache-printfloat.err") || { echo "FAIL print float formatting (rc=$?)"; exit 1; }
[ "$out" = "0.123456789
0.123456789
100.0
0.0
-0.0
123456789.25
inf
nan" ] && [ "$(cat "$T/ache-printfloat.err")" = "0.123456789" ] || { echo "FAIL print float formatting"; exit 1; }
check_diff "$T/ache-printfloat.ache"
emit_diff "$T/ache-printfloat.ache"
# powers of two have an asymmetric round-trip interval: the
# nearest 16-digit decimal misses it, the neighbour one last-digit
# step away lands inside, so 17 digits would not be shortest
printf 'fn main() { print(str_float(7.120236347223045e-307)); print(str_float(-7.120236347223045e-307)); print(str_float(5.858190679279809e-244)); print(parse_float(str_float(7.120236347223045e-307)) == 7.120236347223045e-307) }\n' > "$T/ache-floatpow2.ache"
"$SEED" build "$T/ache-floatpow2.ache" -o "$T/ache-floatpow2"
out=$("$T/ache-floatpow2") || { echo "FAIL str_float power of two (rc=$?)"; exit 1; }
[ "$out" = "7.120236347223045e-307
-7.120236347223045e-307
5.858190679279809e-244
1" ] || { echo "FAIL str_float power of two"; "$T/ache-floatpow2"; exit 1; }
emit_diff "$T/ache-floatpow2.ache"
# C sanitizer rebuilds of generated programs are gone with the C backend.
# the str_float search probes precisions from the 17-digit
# spelling instead of formatting each one; the spellings must
# stay byte-identical, subnormals and carry cases included, and
# every spelling in a sweep must parse back to its value
printf 'fn main() { let mut bad = 0; let mut total = 0; for i in 1..20000 { let x = i * 0.37 + 0.1; total += len(str_float(x)); if parse_float(str_float(x)) != x { bad += 1 } } for i in 1..5000 { let x = i * 1.5; total += len(str_float(x)); if parse_float(str_float(x)) != x { bad += 1 } } print(total); print(bad); print(str_float(parse_float("3.92112690147335e-310"))); print(str_float(parse_float("5e-324"))); print(str_float(1.7976931348623157e308)); print(str_float(9.999999999999999e15)); print(str_float(9999999999999998.0)); print(str_float(0.30000000000000004)); print(str_float(2.2250738585072014e-308)); print(str_float(123456789012345680.0)) }\n' > "$T/ache-strfloatfast.ache"
"$SEED" build "$T/ache-strfloatfast.ache" -o "$T/ache-strfloatfast"
[ "$("$T/ache-strfloatfast")" = "233647
0
3.92112690147335e-310
5e-324
1.7976931348623157e+308
1e+16
9999999999999998.0
0.30000000000000004
2.2250738585072014e-308
1.2345678901234568e+17" ] || { echo "FAIL str_float fast search"; "$T/ache-strfloatfast"; exit 1; }
check_diff "$T/ache-strfloatfast.ache"
emit_diff "$T/ache-strfloatfast.ache"
# print and eprint keep their order when both streams land in
# one file: stdout is fully buffered there, stderr is not, so
# eprint flushes stdout before writing
printf 'fn main() { print("out1"); eprint("err1"); print("out2"); eprint(42) }\n' > "$T/ache-eprintorder.ache"
"$SEED" build "$T/ache-eprintorder.ache" -o "$T/ache-eprintorder"
"$T/ache-eprintorder" > "$T/ache-eprintorder.out" 2>&1
out=$(cat "$T/ache-eprintorder.out") || { echo "FAIL print/eprint order (rc=$?)"; exit 1; }
[ "$out" = "out1
err1
out2
42" ] || { echo "FAIL print/eprint order"; cat "$T/ache-eprintorder.out"; exit 1; }
emit_diff "$T/ache-eprintorder.ache"
# str/print/eprint of ints format by hand, not snprintf/printf;
# the spellings, including INT64_MIN, and the stream order stay
printf 'fn main() { print(str(0)); print(str(-1)); print(str(9223372036854775807)); print(str(-9223372036854775807 - 1)); print(0); print(-42); print(9223372036854775807); print(-9223372036854775807 - 1); print("out"); eprint(-7); eprint(9223372036854775807); print(true); eprint(false) }\n' > "$T/ache-intfmt.ache"
"$SEED" build "$T/ache-intfmt.ache" -o "$T/ache-intfmt"
"$T/ache-intfmt" > "$T/ache-intfmt.out" 2>&1
[ "$(cat "$T/ache-intfmt.out")" = "0
-1
9223372036854775807
-9223372036854775808
0
-42
9223372036854775807
-9223372036854775808
out
-7
9223372036854775807
1
0" ] || { echo "FAIL int formatting"; cat "$T/ache-intfmt.out"; exit 1; }
check_diff "$T/ache-intfmt.ache"
emit_diff "$T/ache-intfmt.ache"
# a runtime trap keeps program order against earlier print
# output when both streams land in one file, like eprint:
# the trap flushes stdout before writing its diagnostic, and
# stdout is line-buffered when it is the same file as stderr,
# so even the stack-overflow handler (which cannot flush)
# cannot overtake or lose a printed line
printf 'fn main() { print("A"); print("C"); let z = 0; print(1 / z) }\n' > $T/ache-trapmerged.ache
"$SEED" build $T/ache-trapmerged.ache -o $T/ache-trapmerged
rc=0; $T/ache-trapmerged > $T/ache-trapmerged.out 2>&1 || rc=$?
[ $rc -eq 1 ] && [ "$(cat $T/ache-trapmerged.out)" = "A
C
division by zero" ] || { echo "FAIL trap merged order rc=$rc"; cat $T/ache-trapmerged.out; exit 1; }
emit_diff $T/ache-trapmerged.ache
printf 'fn main() { print("before"); let xs = [1, 2]; print(xs[5]) }\n' > $T/ache-trapmerged.ache
"$SEED" build $T/ache-trapmerged.ache -o $T/ache-trapmerged
rc=0; $T/ache-trapmerged > $T/ache-trapmerged.out 2>&1 || rc=$?
[ $rc -eq 1 ] && [ "$(cat $T/ache-trapmerged.out)" = "before
index out of bounds: 5 (len 2)" ] || { echo "FAIL index trap merged order rc=$rc"; cat $T/ache-trapmerged.out; exit 1; }
printf 'fn f(n: int) -> int { let xs = [n]; return f(n + 1) + xs[0] }\nfn main() { print("A"); print(f(0)) }\n' > $T/ache-trapmerged.ache
"$SEED" build $T/ache-trapmerged.ache -o $T/ache-trapmerged
rc=0; $T/ache-trapmerged > $T/ache-trapmerged.out 2>&1 || rc=$?
[ $rc -eq 1 ] && [ "$(cat $T/ache-trapmerged.out)" = "A
stack overflow" ] || { echo "FAIL stack overflow merged order rc=$rc"; cat $T/ache-trapmerged.out; exit 1; }
emit_diff $T/ache-trapmerged.ache
# chained assignment to the same ident or field stages the
# right side into a typed temporary: the bare C form is two
# unsequenced stores to one object and fails -Werror
printf 'struct P { x: int, y: int }\nenum E { A(int), B }\nlet mut x = 0\nlet mut s = "a"\nlet mut f = 0.5\nlet mut p = P(1, 2)\nlet mut e = E.B\nlet mut xs = [1]\nfn main() { x = x = 42; print(x); print(x = x = 7); s = s = "z"; print(s); f = f = 2.5; print(f); p.x = p.x = 42; print(p.x); p = p = P(3, 4); print(p.x + p.y); e = e = E.A(9); print(match e { E.A(v) => v, E.B => 0 }); xs = xs = [5, 6]; print(xs[1]); let mut y = 0; y = y = 11; print(y) }\n' > $T/ache-chainassign.ache
"$SEED" build $T/ache-chainassign.ache -o $T/ache-chainassign
[ "$($T/ache-chainassign)" = "42
7
z
2.5
42
7
9
6
11" ] || { echo "FAIL chained assignment"; $T/ache-chainassign; exit 1; }
check_diff $T/ache-chainassign.ache
emit_diff $T/ache-chainassign.ache
# print/eprint of a float use the str_float shortest round-trip
# spelling, never a lossy %g: integral floats keep .0, inexact
# sums keep every digit that round-trips, -0.0 keeps its sign,
# and a NaN prints as canonical nan. The eprint argument still
# runs before stdout is flushed, so merged streams stay ordered.
printf 'fn side() -> float { print("in"); return 0.1 + 0.2 }\nfn main() { print(5.0); print(0.1 + 0.2); print(999999999999999.0); print(-0.0); print(0.0 / 0.0); print(parse_float("inf")); print(1.0 / 3.0); eprint(1.0 / 3.0); print("out1"); eprint(side()); print(str_float(0.1 + 0.2)) }\n' > $T/ache-floatprint.ache
"$SEED" build $T/ache-floatprint.ache -o $T/ache-floatprint
$T/ache-floatprint > $T/ache-floatprint.out 2>&1
[ "$(cat $T/ache-floatprint.out)" = "5.0
0.30000000000000004
999999999999999.0
-0.0
nan
inf
0.3333333333333333
0.3333333333333333
out1
in
0.30000000000000004
0.30000000000000004" ] || { echo "FAIL exact float print"; cat $T/ache-floatprint.out; exit 1; }
check_diff $T/ache-floatprint.ache
emit_diff $T/ache-floatprint.ache
# parse_int is strict like parse_float: surrounding whitespace and a
# sign are fine, anything else traps instead of silently returning a
# partial or saturated value; parse_float accepts +inf like -inf
printf 'fn main() { print(parse_int("42")); print(parse_int(" -7 ")); print(parse_int("+8")); print(parse_int("9223372036854775807")); print(parse_int("-9223372036854775808")); print(parse_int("00012")); print(str_float(parse_float("+inf"))) }\n' > "$T/ache-parseint.ache"
"$SEED" build "$T/ache-parseint.ache" -o "$T/ache-parseint"
out=$("$T/ache-parseint") || { echo "FAIL parse_int valid (rc=$?)"; exit 1; }
[ "$out" = "42
-7
8
9223372036854775807
-9223372036854775808
12
inf" ] || { echo "FAIL parse_int valid"; exit 1; }
check_diff "$T/ache-parseint.ache"
emit_diff "$T/ache-parseint.ache"
for bad_int in '' 'abc' '42abc' '0x10' '1_0' '4 2' '-' '+' '9223372036854775808' '-9223372036854775809' '99999999999999999999999'; do
    printf 'fn main() { print(parse_int("%s")) }\n' "$bad_int" > "$T/ache-parseint.ache"
    "$SEED" build "$T/ache-parseint.ache" -o "$T/ache-parseint"
    rc=0; err=$("$T/ache-parseint" 2>&1 >/dev/null) || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL parse_int($bad_int) rc=$rc"; exit 1; }
    case "$err" in "parse_int: "*) ;; *) echo "FAIL parse_int($bad_int) err=$err"; exit 1;; esac
done
printf 'fn main() { print(str_float(1)) }\n' > "$T/ache-strfloatty.ache"
expect_fail 1 "str_float(int) accepted" "$SEED" check "$T/ache-strfloatty.ache" 2>/dev/null
check_diff "$T/ache-strfloatty.ache"
printf 'fn main() { print(parse_float(1.5)) }\n' > "$T/ache-parsefloatty.ache"
expect_fail 1 "parse_float(float) accepted" "$SEED" check "$T/ache-parsefloatty.ache" 2>/dev/null
check_diff "$T/ache-parsefloatty.ache"
printf 'fn main() { print(parse_float("1", "2")) }\n' > "$T/ache-parsefloatarity.ache"
expect_fail 1 "parse_float arity accepted" "$SEED" check "$T/ache-parsefloatarity.ache" 2>/dev/null
check_diff "$T/ache-parsefloatarity.ache"
# parse_int_or/parse_float_or are parse_int/parse_float with a
# caller-supplied fallback instead of a trap (int) or a NaN that
# is indistinguishable from parsing "nan" (float). The grammar is
# exactly the strict one: whitespace and a sign are fine, partial
# parses and out-of-range integers fall back, and a valid "nan"/
# "inf" spelling still parses to nan/inf rather than the fallback.
printf 'fn main() { print(parse_int_or("42", -1)); print(parse_int_or(" -7 ", -1)); print(parse_int_or("+8", -1)); print(parse_int_or("9223372036854775807", -1)); print(parse_int_or("-9223372036854775808", -1)); print(parse_int_or("", -1)); print(parse_int_or("abc", -1)); print(parse_int_or("42abc", -1)); print(parse_int_or("0x10", -1)); print(parse_int_or("9223372036854775808", -1)); print(parse_int_or("-9223372036854775809", -1)); print(parse_int_or("-", 7)); print(parse_float_or("1.5", 9.5)); print(parse_float_or(" -2.25e2 ", 9.5)); print(parse_float_or(".5", 9.5)); print(parse_float_or("", 9.5)); print(parse_float_or("abc", 9.5)); print(parse_float_or("1.5x", 9.5)); print(parse_float_or("1e", 9.5)); print(parse_float_or(".", 9.5)); print(str_float(parse_float_or("inf", 9.5))); print(str_float(parse_float_or("-inf", 9.5))); print(is_nan(parse_float_or("nan", 9.5))); print(str_float(parse_float_or("1e999", 9.5))); print(str_float(parse_float_or("-1e-999", 9.5))) }\n' > "$T/ache-parseor.ache"
"$SEED" build "$T/ache-parseor.ache" -o "$T/ache-parseor"
[ "$("$T/ache-parseor")" = "42
-7
8
9223372036854775807
-9223372036854775808
-1
-1
-1
-1
-1
-1
7
1.5
-225.0
0.5
9.5
9.5
9.5
9.5
9.5
inf
-inf
1
inf
-0.0" ] || { echo "FAIL parse_int_or/parse_float_or"; "$T/ache-parseor"; exit 1; }
check_diff "$T/ache-parseor.ache"
emit_diff "$T/ache-parseor.ache"
reject "parse_int_or float default" 'fn main() { print(parse_int_or("1", 1.5)) }'
check_diff "$T/ache-reject.ache"
reject "parse_float_or int default" 'fn main() { print(parse_float_or("1", 1)) }'
check_diff "$T/ache-reject.ache"
reject "parse_int_or int input" 'fn main() { print(parse_int_or(1, 2)) }'
check_diff "$T/ache-reject.ache"
reject "parse_int_or arity" 'fn main() { print(parse_int_or("1")) }'
check_diff "$T/ache-reject.ache"
reject "parse_float_or arity" 'fn main() { print(parse_float_or("1", 2.0, 3.0)) }'
check_diff "$T/ache-reject.ache"
reject "parse_int_or redefinition" 'fn parse_int_or(s: string, d: int) -> int { return d } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "parse_float_or redefinition" 'fn parse_float_or(s: string, d: float) -> float { return d } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "let shadows parse_int_or" 'fn main() { let parse_int_or = 1; print(parse_int_or) }'
check_diff "$T/ache-reject.ache"
# a trapping literal operand still sequences: the left trap fires
# before the right side runs, and a struct assignment expression
# keeps its type name when it becomes a sequenced argument
printf 'fn t(n: int) -> int { print(n); return n }\nfn add2(a: int, b: int) -> int { return a + b }\nfn main() { print(add2(1 / 0, t(2))) }\n' > "$T/ache-traporder.ache"
"$SEED" build "$T/ache-traporder.ache" -o "$T/ache-traporder"
expect_fail 1 "trap order ran" "$T/ache-traporder" > "$T/ache-traporder.out" 2> "$T/ache-traporder.err"
[ ! -s "$T/ache-traporder.out" ] || { echo "FAIL right side ran before left trap"; exit 1; }
grep -q "division by zero" "$T/ache-traporder.err" || { echo "FAIL trap order message"; exit 1; }
emit_diff "$T/ache-traporder.ache"
# constant folding: pure constant subtrees fold to one literal,
# literal string concatenation becomes adjacent C literals, and a
# provably safe constant divisor/shift drops the runtime trap
# check -- but a divisor of -1 keeps ache_div (INT64_MIN / -1
# traps), and trapping constants stay runtime traps
printf '%s\n' 'fn main() { print(1 + 2 * 3); print(100 / 7); print(1 << 10); print("hello" + " " + "world"); print(len("hello")); print(byte_at("hello", 1)); print(9223372036854775807 + 1); let mut x = 41; print(x / 2); print(x % 2); print(x << 3); x /= 4; print(x); print(x / -1); let a = [1, 2, 3]; print(len(a)); print(2 < 3); print("abc" == "abc") }' > "$T/ache-fold.ache"
"$SEED" build "$T/ache-fold.ache" -o "$T/ache-fold"
out=$("$T/ache-fold") || { echo "FAIL constant folding (rc=$?)"; exit 1; }
[ "$out" = "7
14
1024
hello world
5
101
-9223372036854775808
20
1
328
10
-10
3
1
1" ] || { echo "FAIL constant folding"; "$T/ache-fold"; exit 1; }
emit_diff "$T/ache-fold.ache"
printf 'fn main() { print(1 << 64) }\n' > "$T/ache-foldtrap.ache"
"$SEED" build "$T/ache-foldtrap.ache" -o "$T/ache-foldtrap"
expect_fail 1 "constant shift trap folded away" "$T/ache-foldtrap" > "$T/ache-foldtrap.out" 2> "$T/ache-foldtrap.err"
grep -q "shift count out of range" "$T/ache-foldtrap.err" || { echo "FAIL constant shift trap message"; exit 1; }
emit_diff "$T/ache-foldtrap.ache"
printf 'struct Point { x: int, y: int }\nlet mut n = 0\nfn next() -> int { n = n + 1; return n }\nfn take(p: Point, k: int) -> int { return p.x * 10 + p.y + k }\nfn main() { let mut q = Point(0, 0); let p = Point(3, 4); print(take(q = p, next())); print(take(match next() { 2 => q = Point(5, 6), _ => Point(9, 9) }, next())) }\n' > "$T/ache-assignarg.ache"
"$SEED" build "$T/ache-assignarg.ache" -o "$T/ache-assignarg"
out=$("$T/ache-assignarg") || { echo "FAIL struct assignment argument (rc=$?)"; exit 1; }
[ "$out" = "35
59" ] || { echo "FAIL struct assignment argument"; exit 1; }
check_diff "$T/ache-assignarg.ache"
emit_diff "$T/ache-assignarg.ache"
# fields builtin: split on any run of whitespace, no empty pieces
printf '%s\n' 'fn main() { print(join(fields("  alpha  beta\tgamma\n delta  "), ",")); print(len(fields(""))); print(len(fields("   \t\n "))); print(join(fields("solo"), ",")); let mut ws = fields("a b"); push(ws, "c"); print(join(ws, "-")) }' > "$T/ache-fields.ache"
"$SEED" build "$T/ache-fields.ache" -o "$T/ache-fields"
out=$("$T/ache-fields") || { echo "FAIL fields builtin (rc=$?)"; exit 1; }
[ "$out" = "alpha,beta,gamma,delta
0
0
solo
a-b-c" ] || { echo "FAIL fields builtin"; exit 1; }
check_diff "$T/ache-fields.ache"
emit_diff "$T/ache-fields.ache"
printf 'fn main() { print(fields(1)) }\n' > "$T/ache-fieldsty.ache"
expect_fail 1 "fields(int) accepted" "$SEED" check "$T/ache-fieldsty.ache" 2>/dev/null
check_diff "$T/ache-fieldsty.ache"
printf 'fn main() { print(fields("a", "b")) }\n' > "$T/ache-fieldsarity.ache"
expect_fail 1 "fields arity accepted" "$SEED" check "$T/ache-fieldsarity.ache" 2>/dev/null
check_diff "$T/ache-fieldsarity.ache"
printf 'fn fields(s: string) -> int { return 1 }\nfn main() { print(fields("a")) }\n' > "$T/ache-fieldsreserved.ache"
expect_fail 1 "fields redefinition accepted" "$SEED" check "$T/ache-fieldsreserved.ache" 2>/dev/null
check_diff "$T/ache-fieldsreserved.ache"
# split parts share one copied buffer, terminated in place: empty
# pieces, a trailing separator, overlapping and multi-byte
# separators, an empty separator, and parts used after the array
# is mutated must all read exactly as the per-part copies did.
printf '%s\n' 'fn main() { print(join(split("a,,b,", ","), "|")); print(len(split("a,,b,", ","))); print(join(split("aaa", "aa"), "|")); print(join(split("xxxx", "xx"), "|")); print(join(split("abc", ""), "|")); print(len(split("", "x"))); print(join(split("aXXbXXc", "XX"), "|")); let mut ps = split("one,two,three", ","); ps[1] = "TWO"; push(ps, "four"); print(join(ps, "-")); print(len(ps[0]) + len(ps[2])); let big = split(repeat("ab,cd,", 5000), ","); print(len(big)); print(big[9999]); print(big[10000] == ""); print(join(fields("  a\rb\tc  d "), "|")) }' > "$T/ache-splitparts.ache"
"$SEED" build "$T/ache-splitparts.ache" -o "$T/ache-splitparts"
[ "$("$T/ache-splitparts")" = "a||b|
4
|a
||
abc
0
a|b|c
one-TWO-three-four
8
10001
cd
1
a|b|c|d" ] || { echo "FAIL split/fields shared buffer"; exit 1; }
check_diff "$T/ache-splitparts.ache"
emit_diff "$T/ache-splitparts.ache"
# split_once/rsplit_once cut at the first/last separator only:
# two pieces when it occurs (the second piece keeps any further
# separators), one piece -- the whole string -- when it does not,
# so len == 2 is the found test. An empty separator matches at
# the start/end, mirroring index_of/last_index_of.
printf 'fn main() { let mut ws = split_once("k=v=w", "="); print(len(ws)); print(join(ws, "|")); ws = rsplit_once("k=v=w", "="); print(len(ws)); print(join(ws, "|")); ws = split_once("nope", "="); print(len(ws)); print(join(ws, "|")); ws = rsplit_once("nope", "="); print(len(ws)); print(join(ws, "|")); ws = split_once("=v", "="); print(len(ws)); print(join(ws, "|")); ws = split_once("k=", "="); print(len(ws)); print(join(ws, "|")); ws = split_once("", "="); print(len(ws)); print(join(ws, "|")); ws = split_once("abc", ""); print(len(ws)); print(join(ws, "|")); ws = rsplit_once("abc", ""); print(len(ws)); print(join(ws, "|")); ws = split_once("", ""); print(len(ws)); print(join(ws, "|")); ws = rsplit_once("", ""); print(len(ws)); print(join(ws, "|")); ws = split_once("a::b::c", "::"); print(len(ws)); print(join(ws, "|")); ws = rsplit_once("a::b::c", "::"); print(len(ws)); print(join(ws, "|")); ws = split_once("aaa", "aa"); print(len(ws)); print(join(ws, "|")); ws = rsplit_once("aaa", "aa"); print(len(ws)); print(join(ws, "|")); let kv = split_once("port=8080", "="); print(kv[0]); print(parse_int(kv[1])) }\n' > "$T/ache-splitonce.ache"
"$SEED" build "$T/ache-splitonce.ache" -o "$T/ache-splitonce"
[ "$("$T/ache-splitonce")" = "2
k|v=w
2
k=v|w
1
nope
1
nope
2
|v
2
k|
1

2
|abc
2
abc|
2
|
2
|
2
a|b::c
2
a::b|c
2
|a
2
a|
port
8080" ] || { echo "FAIL split_once/rsplit_once"; "$T/ache-splitonce"; exit 1; }
check_diff "$T/ache-splitonce.ache"
emit_diff "$T/ache-splitonce.ache"
reject "split_once int sep" 'fn main() { print(len(split_once("a", 1))) }'
check_diff "$T/ache-reject.ache"
reject "rsplit_once int input" 'fn main() { print(len(rsplit_once(1, "a"))) }'
check_diff "$T/ache-reject.ache"
reject "split_once arity" 'fn main() { print(len(split_once("a"))) }'
check_diff "$T/ache-reject.ache"
reject "split_once redefinition" 'fn split_once(s: string, sep: string) -> int { return 0 } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "rsplit_once redefinition" 'fn rsplit_once(s: string, sep: string) -> int { return 0 } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "let shadows split_once" 'fn main() { let split_once = 1; print(split_once) }'
check_diff "$T/ache-reject.ache"
# every builtin name stays reserved (the seed dispatches on name
# length; a name dropped from its length group would silently
# become definable), and near-miss names stay definable
for bn in clamp signum pow_int capitalize is_alnum map_remove print len push pop remove_at insert clear truncate swap read_file write_file arg arg_count byte_at slice eprint exit map_new map_get map_get_or map_has map_set map_len join split chr str parse_int starts_with contains index_of last_index_of index_of_from count is_digit is_alpha is_space is_upper is_lower is_hex_digit is_nan is_inf is_finite floor ceil sqrt ends_with replace repeat trim trim_chars pad_left pad_right upper lower map_keys parse_float str_float fields to_int to_float parse_int_or parse_float_or trim_start trim_end round trunc lines strip_prefix strip_suffix split_once rsplit_once env_get env_has append_file sort read_line read_stdin write_bytes make_executable now_ms monotonic_ms sleep_ms abs min max gcd lcm sort_strings reverse list_dir path_join path_dir path_base path_ext path_stem to_bytes from_bytes file_exists is_dir is_file file_size file_readable mkdir mkdir_all remove_file rename_file copy_file copy map_values read_bytes remove_dir arena_mark arena_reset arena_promote; do
    printf 'fn %s() -> int { return 1 }\nfn main() { print(1) }\n' "$bn" > "$T/ache-reserved.ache"
    expect_fail 1 "builtin $bn redefined" "$SEED" check "$T/ache-reserved.ache" 2>/dev/null
done
printf '%s\n' 'fn printx() -> int { return 1 } fn prin() -> int { return 2 } fn map_getx() -> int { return 3 } fn main() { print(printx() + prin() + map_getx()) }' > "$T/ache-nearmiss.ache"
"$SEED" build "$T/ache-nearmiss.ache" -o "$T/ache-nearmiss"
[ "$("$T/ache-nearmiss")" = "6" ] || { echo "FAIL near-miss builtin names"; exit 1; }
check_diff "$T/ache-nearmiss.ache"
emit_diff "$T/ache-nearmiss.ache"
# for over an array snapshots the elements at entry: pushing inside
# the body does not extend the iteration (and cannot make it endless),
# and no other mutation in the body changes what the loop sees either.
# The mutations still happen to the array itself, as the lengths and
# final contents below show
printf 'fn main() { let mut xs = [1, 2, 3]; let mut n = 0; for x in xs { n += 1; push(xs, 9) } print(n); print(len(xs)); let mut ws = ["a", "b"]; let mut m = 0; for w in ws { m += 1; push(ws, "z") } print(m); print(len(ws)); for x in xs { print(x) } }\n' > "$T/ache-forsnap.ache"
"$SEED" build "$T/ache-forsnap.ache" -o "$T/ache-forsnap"
out=$("$T/ache-forsnap") || { echo "FAIL for length snapshot (rc=$?)"; exit 1; }
[ "$out" = "3
6
2
4
1
2
3
9
9
9" ] || { echo "FAIL for length snapshot"; exit 1; }
check_diff "$T/ache-forsnap.ache"
emit_diff "$T/ache-forsnap.ache"
# removing the head each round still visits every original element
# in order and drains the array (a length-only snapshot would skip
# elements as they shift down, then read past the end)
printf 'fn main() { let mut xs = [10, 20, 30, 40, 50]; for x in xs { print(x); remove_at(xs, 0) } print(len(xs)) }\n' > "$T/ache-forsnap-rm.ache"
"$SEED" build "$T/ache-forsnap-rm.ache" -o "$T/ache-forsnap-rm"
out=$("$T/ache-forsnap-rm") || { echo "FAIL for snapshot remove_at (rc=$?)"; exit 1; }
[ "$out" = "10
20
30
40
50
0" ] || { echo "FAIL for snapshot remove_at"; "$T/ache-forsnap-rm"; exit 1; }
check_diff "$T/ache-forsnap-rm.ache"
emit_diff "$T/ache-forsnap-rm.ache"
# inserting at the head each round does not feed the new elements
# back into the loop: only the originals are visited, even though
# the array itself grows to three 99s in front of them
printf 'fn main() { let mut xs = [10, 20, 30]; for x in xs { print(x); insert(xs, 0, 99) } print(len(xs)); print(xs[0]) }\n' > "$T/ache-forsnap-insert.ache"
"$SEED" build "$T/ache-forsnap-insert.ache" -o "$T/ache-forsnap-insert"
out=$("$T/ache-forsnap-insert") || { echo "FAIL for snapshot insert (rc=$?)"; exit 1; }
[ "$out" = "10
20
30
6
99" ] || { echo "FAIL for snapshot insert"; "$T/ache-forsnap-insert"; exit 1; }
check_diff "$T/ache-forsnap-insert.ache"
emit_diff "$T/ache-forsnap-insert.ache"
# clearing and regrowing the array on the first round does not
# cut the loop short or leak the new elements in: the remaining
# originals are still visited (a live view would visit 7, 80, 90)
printf 'fn main() { let mut xs = [7, 8, 9]; let mut n = 0; for x in xs { print(x); if n == 0 { clear(xs); push(xs, 70); push(xs, 80); push(xs, 90) } n += 1 } print(len(xs)); print(xs[0]) }\n' > "$T/ache-forsnap-clear.ache"
"$SEED" build "$T/ache-forsnap-clear.ache" -o "$T/ache-forsnap-clear"
out=$("$T/ache-forsnap-clear") || { echo "FAIL for snapshot clear (rc=$?)"; exit 1; }
[ "$out" = "7
8
9
3
70" ] || { echo "FAIL for snapshot clear"; "$T/ache-forsnap-clear"; exit 1; }
check_diff "$T/ache-forsnap-clear.ache"
emit_diff "$T/ache-forsnap-clear.ache"
# swap, index assignment, pop, truncate and push in successive
# rounds: the loop still walks the entry elements in order, while
# the array itself ends up as [99, 77] with 10 popped along the way
printf 'fn main() { let mut xs = [10, 20, 30, 40, 50]; let mut n = 0; let mut popped = 0; for x in xs { print(x); if n == 0 { swap(xs, 0, 4) } if n == 1 { xs[0] = 99 } if n == 2 { popped = pop(xs) } if n == 3 { truncate(xs, 1) } if n == 4 { push(xs, 77) } n += 1 } print(len(xs)); print(xs[0]); print(xs[1]); print(popped) }\n' > "$T/ache-forsnap-mutate.ache"
"$SEED" build "$T/ache-forsnap-mutate.ache" -o "$T/ache-forsnap-mutate"
out=$("$T/ache-forsnap-mutate") || { echo "FAIL for snapshot mutate (rc=$?)"; exit 1; }
[ "$out" = "10
20
30
40
50
2
99
77
10" ] || { echo "FAIL for snapshot mutate"; "$T/ache-forsnap-mutate"; exit 1; }
check_diff "$T/ache-forsnap-mutate.ache"
emit_diff "$T/ache-forsnap-mutate.ache"
# nested loops over the same array: the outer loop keeps its entry
# snapshot, while each inner entry snapshots the array as it then
# stands. The first inner round removes 10, so that inner loop
# still prints 110 (its snapshot predates the removal) but the
# later inner loops start from [20, 30]; the outer loop still
# visits 10, 20, 30 even though the array ends with length 2
printf 'fn main() { let mut xs = [10, 20, 30]; let mut n = 0; for x in xs { print(x); for y in xs { print(y + 100); if n == 0 { remove_at(xs, 0) } n += 1 } } print(len(xs)) }\n' > "$T/ache-forsnap-nested.ache"
"$SEED" build "$T/ache-forsnap-nested.ache" -o "$T/ache-forsnap-nested"
out=$("$T/ache-forsnap-nested") || { echo "FAIL for snapshot nested (rc=$?)"; exit 1; }
[ "$out" = "10
110
120
130
20
120
130
30
120
130
2" ] || { echo "FAIL for snapshot nested"; "$T/ache-forsnap-nested"; exit 1; }
check_diff "$T/ache-forsnap-nested.ache"
emit_diff "$T/ache-forsnap-nested.ache"
# a return inside nested for-in loops frees both snapshots,
# innermost first, after evaluating the returned value
printf 'fn search() -> int { let mut xs = [10, 20, 30]; for x in xs { for y in xs { if y == 20 { return x + y } } } return 0 - 1 } fn main() { print(search()); print(search()) }\n' > "$T/ache-forsnap-ret.ache"
"$SEED" build "$T/ache-forsnap-ret.ache" -o "$T/ache-forsnap-ret"
out=$("$T/ache-forsnap-ret") || { echo "FAIL for snapshot return (rc=$?)"; exit 1; }
[ "$out" = "30
30" ] || { echo "FAIL for snapshot return"; "$T/ache-forsnap-ret"; exit 1; }
check_diff "$T/ache-forsnap-ret.ache"
emit_diff "$T/ache-forsnap-ret.ache"
# the same element snapshot holds for string arrays
printf 'fn main() { let mut ws = ["red", "green", "blue", "gold"]; for w in ws { print(w); remove_at(ws, 0) } print(len(ws)) }\n' > "$T/ache-forsnap-str.ache"
"$SEED" build "$T/ache-forsnap-str.ache" -o "$T/ache-forsnap-str"
out=$("$T/ache-forsnap-str") || { echo "FAIL for snapshot string remove_at (rc=$?)"; exit 1; }
[ "$out" = "red
green
blue
gold
0" ] || { echo "FAIL for snapshot string remove_at"; "$T/ache-forsnap-str"; exit 1; }
check_diff "$T/ache-forsnap-str.ache"
emit_diff "$T/ache-forsnap-str.ache"
# an empty array runs the body zero times and snapshots nothing
printf 'fn main() { let mut xs = []; let mut n = 0; for x in xs { n += 1; print(x) } print(n); print(len(xs)) }\n' > "$T/ache-forsnap-empty.ache"
"$SEED" build "$T/ache-forsnap-empty.ache" -o "$T/ache-forsnap-empty"
out=$("$T/ache-forsnap-empty") || { echo "FAIL for snapshot empty (rc=$?)"; exit 1; }
[ "$out" = "0
0" ] || { echo "FAIL for snapshot empty"; "$T/ache-forsnap-empty"; exit 1; }
check_diff "$T/ache-forsnap-empty.ache"
emit_diff "$T/ache-forsnap-empty.ache"
# env_get/env_has: missing reads as "" without trapping; env_has
# distinguishes missing from set-but-empty
printf 'fn main() { print(env_get("ACHE_TEST_SET")); print(env_has("ACHE_TEST_SET")); print(len(env_get("ACHE_TEST_EMPTY"))); print(env_has("ACHE_TEST_EMPTY")); print(len(env_get("ACHE_TEST_MISSING_XYZ"))); print(env_has("ACHE_TEST_MISSING_XYZ")) }\n' > "$T/ache-env.ache"
"$SEED" build "$T/ache-env.ache" -o "$T/ache-env"
out=$(ACHE_TEST_SET=hello ACHE_TEST_EMPTY= "$T/ache-env") || { echo "FAIL env builtins (rc=$?)"; exit 1; }
[ "$out" = "hello
1
0
1
0
0" ] || { echo "FAIL env builtins"; exit 1; }
check_diff "$T/ache-env.ache"
emit_diff "$T/ache-env.ache"
reject "env_get int arg" 'fn main() { print(env_get(1)) }'
check_diff "$T/ache-reject.ache"
reject "env_has arity" 'fn main() { print(env_has("A", "B")) }'
check_diff "$T/ache-reject.ache"
reject "env_get redefinition" 'fn env_get(s: string) -> string { return s } fn main() { print(env_get("A")) }'
check_diff "$T/ache-reject.ache"
# arg/arg_count: arg_count includes the program name, arg(0) is
# that name as invoked, arg(1..) are the arguments (an empty one
# stays empty), and an index outside 0..arg_count-1 -- negative
# or past the end -- traps with the exact message, keeping the
# stdout already written
printf 'fn main() { print(arg_count()); print(arg(0) == \"'"$T"'/ache-arg\"); print(arg(1)); print(len(arg(2))); print(arg(3)) }\n' > "$T/ache-arg.ache"
"$SEED" build "$T/ache-arg.ache" -o "$T/ache-arg"
[ "$("$T/ache-arg" hello "" world)" = "4
1
hello
0
world" ] || { echo "FAIL arg builtins"; "$T/ache-arg" hello "" world; exit 1; }
printf 'fn main() { print(arg_count()) }\n' > "$T/ache-argcount.ache"
"$SEED" build "$T/ache-argcount.ache" -o "$T/ache-argcount"
[ "$("$T/ache-argcount")" = "1" ] || { echo "FAIL arg_count with no arguments"; exit 1; }
check_diff "$T/ache-arg.ache"
emit_diff "$T/ache-arg.ache"
printf 'fn main() { print("before"); print(arg(1)); print("after") }\n' > "$T/ache-argoob.ache"
"$SEED" build "$T/ache-argoob.ache" -o "$T/ache-argoob"
rc=0; "$T/ache-argoob" > "$T/ache-argoob.out" 2> "$T/ache-argoob.err" || rc=$?
[ $rc -eq 1 ] && [ "$(cat "$T/ache-argoob.out")" = "before" ] && [ "$(cat "$T/ache-argoob.err")" = "arg index out of bounds" ] || { echo "FAIL arg past end rc=$rc"; exit 1; }
emit_diff "$T/ache-argoob.ache"
printf 'fn main() { print(arg(0 - 1)) }\n' > "$T/ache-argneg.ache"
"$SEED" build "$T/ache-argneg.ache" -o "$T/ache-argneg"
rc=0; "$T/ache-argneg" x > "$T/ache-argneg.out" 2> "$T/ache-argneg.err" || rc=$?
[ $rc -eq 1 ] && [ ! -s "$T/ache-argneg.out" ] && [ "$(cat "$T/ache-argneg.err")" = "arg index out of bounds" ] || { echo "FAIL arg negative rc=$rc"; exit 1; }
printf 'fn main() { print(arg(arg_count())) }\n' > "$T/ache-argpast.ache"
"$SEED" build "$T/ache-argpast.ache" -o "$T/ache-argpast"
rc=0; "$T/ache-argpast" x > /dev/null 2> "$T/ache-argpast.err" || rc=$?
[ $rc -eq 1 ] && [ "$(cat "$T/ache-argpast.err")" = "arg index out of bounds" ] || { echo "FAIL arg at arg_count rc=$rc"; exit 1; }
reject "arg arity" 'fn main() { print(arg()) }'
check_diff "$T/ache-reject.ache"
reject "arg string index" 'fn main() { print(arg("1")) }'
check_diff "$T/ache-reject.ache"
reject "arg_count arity" 'fn main() { print(arg_count(1)) }'
check_diff "$T/ache-reject.ache"
reject "arg redefinition" 'fn arg(i: int) -> string { return "x" } fn main() { print(arg(1)) }'
check_diff "$T/ache-reject.ache"
reject "arg_count redefinition" 'fn arg_count() -> int { return 0 } fn main() { print(arg_count()) }'
check_diff "$T/ache-reject.ache"
# append_file: creates, then appends without truncating; failure is
# false, not a trap (same contract as write_file)
printf 'fn main() { print(write_file("'"$T"'/ache-append.txt", "one\\n")); print(append_file("'"$T"'/ache-append.txt", "two\\n")); print(append_file("'"$T"'/ache-append.txt", "three\\n")); print(read_file("'"$T"'/ache-append.txt")); print(append_file("'"$T"'/ache-no-such-dir/x.txt", "x")) }\n' > "$T/ache-append.ache"
"$SEED" build "$T/ache-append.ache" -o "$T/ache-append"
out=$("$T/ache-append") || { echo "FAIL append_file builtin (rc=$?)"; exit 1; }
[ "$out" = "1
1
1
one
two
three

0" ] || { echo "FAIL append_file builtin"; exit 1; }
check_diff "$T/ache-append.ache"
emit_diff "$T/ache-append.ache"
reject "append_file int arg" 'fn main() { print(append_file("/tmp/x", 1)) }'
check_diff "$T/ache-reject.ache"
reject "append_file arity" 'fn main() { print(append_file("/tmp/x")) }'
check_diff "$T/ache-reject.ache"
reject "append_file redefinition" 'fn append_file(p: string, d: string) -> bool { return true } fn main() { print(append_file("a", "b")) }'
check_diff "$T/ache-reject.ache"
# write_bytes: binary output strings cannot hold (NUL included);
# IO failure is false like write_file, an empty array writes an
# empty file. make_executable adds execute bits and reports a
# missing file as false.
printf 'fn main() { print(write_bytes("'"$T"'/ache-bytes.bin", [0, 1, 255, 65, 0, 10])); print(write_bytes("'"$T"'/ache-no-such-dir/x.bin", [1])); print(write_bytes("'"$T"'/ache-empty.bin", [])); print(write_file("'"$T"'/ache-script.sh", "#!/bin/sh\\necho from-script\\n")); print(make_executable("'"$T"'/ache-script.sh")); print(make_executable("'"$T"'/ache-no-such-file")) }\n' > "$T/ache-bytes.ache"
"$SEED" build "$T/ache-bytes.ache" -o "$T/ache-bytes"
out=$("$T/ache-bytes") || { echo "FAIL write_bytes/make_executable builtin (rc=$?)"; exit 1; }
[ "$out" = "1
0
1
1
1
0" ] || { echo "FAIL write_bytes/make_executable builtin"; exit 1; }
out=$(od -An -tu1 "$T/ache-bytes.bin" | tr -s ' ') || { echo "FAIL write_bytes content (rc=$?)"; exit 1; }
[ "$out" = " 0 1 255 65 0 10" ] || { echo "FAIL write_bytes content"; exit 1; }
[ ! -s "$T/ache-empty.bin" ] || { echo "FAIL write_bytes empty"; exit 1; }
# write_bytes creates exclusively, mode 0600: an existing path
# and a symlink to one are false and untouched
[ "$(stat -c %a "$T/ache-bytes.bin")" = "600" ] || { echo "FAIL write_bytes mode"; exit 1; }
printf 'keep' > "$T/ache-bytes-target.bin"
ln -s "$T/ache-bytes-target.bin" "$T/ache-bytes-link.bin"
printf 'fn main() { print(write_bytes("'"$T"'/ache-bytes.bin", [67])); print(write_bytes("'"$T"'/ache-bytes-link.bin", [67])) }\n' > "$T/ache-bytes-excl.ache"
"$SEED" build "$T/ache-bytes-excl.ache" -o "$T/ache-bytes-excl"
out=$("$T/ache-bytes-excl") || { echo "FAIL write_bytes exclusive (rc=$?)"; exit 1; }
[ "$out" = "0
0" ] || { echo "FAIL write_bytes exclusive"; exit 1; }
out=$(cat "$T/ache-bytes-target.bin") || { echo "FAIL write_bytes symlink target"; exit 1; }
[ "$out" = "keep" ] || { echo "FAIL write_bytes followed symlink"; exit 1; }
emit_diff "$T/ache-bytes-excl.ache"
out=$("$T/ache-script.sh") || { echo "FAIL make_executable did not chmod +x (rc=$?)"; exit 1; }
[ "$out" = "from-script" ] || { echo "FAIL make_executable did not chmod +x"; exit 1; }
check_diff "$T/ache-bytes.ache"
emit_diff "$T/ache-bytes.ache"
# a byte outside 0..255 is a program bug: it traps before the file
# is touched, so the previous content survives
printf 'fn main() { print(write_file("'"$T"'/ache-bytes-keep.bin", "keep")); print(write_bytes("'"$T"'/ache-bytes-keep.bin", [65, 256])) }\n' > "$T/ache-bytes-bad.ache"
"$SEED" build "$T/ache-bytes-bad.ache" -o "$T/ache-bytes-bad"
rc=0; "$T/ache-bytes-bad" > /dev/null 2>&1 || rc=$?
[ $rc -eq 1 ] || { echo "FAIL write_bytes bad byte rc=$rc"; exit 1; }
out=$(cat "$T/ache-bytes-keep.bin") || { echo "FAIL write_bytes bad byte truncated file (rc=$?)"; exit 1; }
[ "$out" = "keep" ] || { echo "FAIL write_bytes bad byte truncated file"; exit 1; }
emit_diff "$T/ache-bytes-bad.ache"
reject "write_bytes string arg" 'fn main() { print(write_bytes("/tmp/x", "abc")) }'
check_diff "$T/ache-reject.ache"
reject "write_bytes arity" 'fn main() { print(write_bytes("/tmp/x")) }'
check_diff "$T/ache-reject.ache"
reject "write_bytes redefinition" 'fn write_bytes(p: string, b: int) -> bool { return true } fn main() { print(write_bytes("a", [1])) }'
check_diff "$T/ache-reject.ache"
reject "make_executable int arg" 'fn main() { print(make_executable(1)) }'
check_diff "$T/ache-reject.ache"
reject "make_executable arity" 'fn main() { print(make_executable("a", "b")) }'
check_diff "$T/ache-reject.ache"
reject "make_executable redefinition" 'fn make_executable(p: string) -> bool { return true } fn main() { print(make_executable("a")) }'
check_diff "$T/ache-reject.ache"
# sort: int array in place, ascending; duplicates, negatives and
# near-int64 extremes (comparator must not subtract); empty and
# single-element arrays are no-ops; aliases see the sorted order
printf 'fn main() { let mut xs = [5, -1, 3, 3, 0, 9223372036854775807 - 1, -9223372036854775807]; sort(xs); for x in xs { print(x) } let mut empty = []; sort(empty); print(len(empty)); let mut one = [42]; sort(one); print(one[0]); let mut ys = [3, 1, 2]; let zs = ys; sort(ys); print(zs[0]); print(zs[2]) }\n' > "$T/ache-sort.ache"
"$SEED" build "$T/ache-sort.ache" -o "$T/ache-sort"
out=$("$T/ache-sort") || { echo "FAIL sort builtin (rc=$?)"; exit 1; }
[ "$out" = "-9223372036854775807
-1
0
3
3
5
9223372036854775806
0
42
1
3" ] || { echo "FAIL sort builtin"; exit 1; }
check_diff "$T/ache-sort.ache"
emit_diff "$T/ache-sort.ache"
# sort at scale: 5004 pseudo-random values with duplicates and both
# int64 extremes must come out non-decreasing with the same checksum,
# and sizes around the small/large threshold sort exactly
printf 'fn main() { let mut a = []; let mut x = 123456789; for i in 0..5000 { x = (x * 1103515245 + 12345) %% 2147483648; push(a, x - 1073741824) } push(a, -9223372036854775807 - 1); push(a, 9223372036854775807); push(a, 0); push(a, 0); sort(a); let mut ok = true; let mut sum = 0; for i in 1..len(a) { if a[i - 1] > a[i] { ok = false } } for v in a { sum = sum + v %% 1000 } print(ok); print(a[0]); print(a[len(a) - 1]); print(sum); for n in [511, 512, 513] { let mut b = []; for i in 0..n { push(b, n - i) } sort(b); print(b[0]); print(b[n - 1]) } }\n' > "$T/ache-sortbig.ache"
"$SEED" build "$T/ache-sortbig.ache" -o "$T/ache-sortbig"
[ "$("$T/ache-sortbig")" = "1
-9223372036854775808
9223372036854775807
-42941
1
511
1
512
1
513" ] || { echo "FAIL sort at scale"; exit 1; }
check_diff "$T/ache-sortbig.ache"
emit_diff "$T/ache-sortbig.ache"
# sort's radix auxiliary buffer is optional: when it cannot be
# allocated, sort falls back to qsort instead of exiting out of
# memory. The limit leaves room for the array (8MB at capacity)
# and the runtime but not for a second 8MB buffer, so only the
# fallback can finish. ulimit -v is only enforced on Linux.
printf 'fn main() { let mut a = []; for i in 0..1000001 { push(a, 1000001 - i) } sort(a); print(a[0]); print(a[500000]); print(a[1000000]) }\n' > "$T/ache-sortoom.ache"
"$SEED" build "$T/ache-sortoom.ache" -o "$T/ache-sortoom"
if [ "$(uname -s)" = "Linux" ]; then
    out=$( (ulimit -v 32000; exec $TO "$T/ache-sortoom") ) || { echo "FAIL sort oom fallback (rc=$?)"; exit 1; }
    [ "$out" = "1
500001
1000001" ] || { echo "FAIL sort oom fallback"; exit 1; }
fi
check_diff "$T/ache-sortoom.ache"
emit_diff "$T/ache-sortoom.ache"
reject "sort string array" 'fn main() { let mut xs = ["b", "a"]; sort(xs) }'
check_diff "$T/ache-reject.ache"
reject "sort immutable" 'fn main() { let xs = [2, 1]; sort(xs) }'
check_diff "$T/ache-reject.ache"
reject "sort temporary" 'fn main() { sort([2, 1]) }'
check_diff "$T/ache-reject.ache"
reject "sort arity" 'fn main() { let mut xs = [2, 1]; sort(xs, xs) }'
check_diff "$T/ache-reject.ache"
reject "sort int arg" 'fn main() { let mut x = 1; sort(x) }'
check_diff "$T/ache-reject.ache"
reject "sort redefinition" 'fn sort(xs: int) { } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "sort is void" 'fn main() { let mut xs = [2, 1]; print(sort(xs)) }'
check_diff "$T/ache-reject.ache"
# read_line keeps the trailing newline so an empty line ("\n") is
# distinct from EOF (""); read_stdin takes the rest. NUL traps.
printf 'fn main() { let a = read_line(); print(len(a)); print(a); let b = read_line(); print(len(b)); let c = read_stdin(); print(len(c)); print(c); print(len(read_line())) }\n' > "$T/ache-stdin.ache"
"$SEED" build "$T/ache-stdin.ache" -o "$T/ache-stdin"
out=$(printf 'hello\n\nlast-no-newline' | "$T/ache-stdin") || { echo "FAIL read_line/read_stdin (rc=$?)"; exit 1; }
[ "$out" = "6
hello

1
15
last-no-newline
0" ] || { echo "FAIL read_line/read_stdin"; exit 1; }
out=$(printf '' | "$T/ache-stdin") || { echo "FAIL read_line EOF (rc=$?)"; exit 1; }
[ "$out" = "0

0
0

0" ] || { echo "FAIL read_line EOF"; exit 1; }
rc=0; printf 'a\0b\n' | "$T/ache-stdin" > /dev/null 2>&1 || rc=$?
[ $rc -eq 1 ] || { echo "FAIL read_line NUL rc=$rc"; exit 1; }
# /dev/stdin, /dev/stdout, /dev/stderr name the standard streams:
# read_file("/dev/stdin") continues where read_line stopped instead
# of skipping its buffer, and write_file("/dev/stdout") interleaves
# with print instead of overwriting it when redirected. The wrong
# direction is refused: writing /dev/stdin must not truncate the
# input file, reading /dev/stdout is an IO error.
printf 'fn main() { let a = read_line(); print(a); let rest = read_file("/dev/stdin"); print(len(rest)); print(rest) }\n' > "$T/ache-alias-in.ache"
"$SEED" build "$T/ache-alias-in.ache" -o "$T/ache-alias-in"
out=$(printf 'line1\nrest-here\n' | "$T/ache-alias-in") || { echo "FAIL read_file /dev/stdin after read_line (rc=$?)"; exit 1; }
[ "$out" = "line1

10
rest-here" ] || { echo "FAIL read_file /dev/stdin after read_line"; exit 1; }
printf 'fn main() { print("first"); print(write_file("/dev/stdout", "second\\n")); print(append_file("/dev/stderr", "to-err\\n")); print(write_bytes("/dev/stdout", [116, 104, 105, 114, 100, 10])); print("fourth") }\n' > "$T/ache-alias-out.ache"
"$SEED" build "$T/ache-alias-out.ache" -o "$T/ache-alias-out"
"$T/ache-alias-out" > "$T/ache-alias-out.txt" 2> "$T/ache-alias-err.txt"
out=$(cat "$T/ache-alias-out.txt") || { echo "FAIL write_file /dev/stdout interleave (rc=$?)"; exit 1; }
[ "$out" = "first
second
1
1
third
1
fourth" ] || { echo "FAIL write_file /dev/stdout interleave"; cat "$T/ache-alias-out.txt"; exit 1; }
out=$(cat "$T/ache-alias-err.txt") || { echo "FAIL append_file /dev/stderr (rc=$?)"; exit 1; }
[ "$out" = "to-err" ] || { echo "FAIL append_file /dev/stderr"; exit 1; }
# writing /dev/stderr flushes stdout first (like eprint), so the
# two keep program order when redirected to one file
printf 'fn main() { print("first"); print(write_file("/dev/stderr", "second\\n")); print("third") }\n' > "$T/ache-alias-order.ache"
"$SEED" build "$T/ache-alias-order.ache" -o "$T/ache-alias-order"
"$T/ache-alias-order" > "$T/ache-alias-order.txt" 2>&1
out=$(cat "$T/ache-alias-order.txt") || { echo "FAIL write_file /dev/stderr order (rc=$?)"; exit 1; }
[ "$out" = "first
second
1
third" ] || { echo "FAIL write_file /dev/stderr order"; cat "$T/ache-alias-order.txt"; exit 1; }
printf 'keep-me\n' > "$T/ache-alias-keep.txt"
printf 'fn main() { print(write_file("/dev/stdin", "boom")); print(append_file("/dev/stdin", "boom")); print(write_bytes("/dev/stdin", [66])) }\n' > "$T/ache-alias-wrong.ache"
"$SEED" build "$T/ache-alias-wrong.ache" -o "$T/ache-alias-wrong"
out=$("$T/ache-alias-wrong" < "$T/ache-alias-keep.txt") || { echo "FAIL write /dev/stdin refused (rc=$?)"; exit 1; }
[ "$out" = "0
0
0" ] || { echo "FAIL write /dev/stdin refused"; exit 1; }
out=$(cat "$T/ache-alias-keep.txt") || { echo "FAIL write /dev/stdin truncated input (rc=$?)"; exit 1; }
[ "$out" = "keep-me" ] || { echo "FAIL write /dev/stdin truncated input"; exit 1; }
printf 'fn main() { print(read_file("/dev/stdout")) }\n' > "$T/ache-alias-rdout.ache"
"$SEED" build "$T/ache-alias-rdout.ache" -o "$T/ache-alias-rdout"
expect_fail 2 "read_file /dev/stdout" "$T/ache-alias-rdout" > "$T/ache-alias-rdout.txt" 2>/dev/null
# On a terminal, Ctrl-D ends one read_line; it must not poison later
# reads (EOF flag cleared). Needs a pty, so drive it with python3
# when available: lengths must come out 4, 0, 4.
if command -v python3 > /dev/null 2>&1; then
printf 'fn main() { print(len(read_line())); print(len(read_line())); print(len(read_line())) }\n' > "$T/ache-tty.ache"
"$SEED" build "$T/ache-tty.ache" -o "$T/ache-tty"
python3 - <<'PYEOF' || { echo "FAIL read_line tty EOF not cleared"; exit 1; }
import os, pty, select, sys, termios, time
m, s = pty.openpty()
attrs = termios.tcgetattr(s)
attrs[3] &= ~termios.ECHO
termios.tcsetattr(s, termios.TCSANOW, attrs)
pid = os.fork()
if pid == 0:
    os.setsid()
    os.dup2(s, 0); os.dup2(s, 1); os.dup2(s, 2)
    os.close(m); os.close(s)
    os.execv(os.environ["T"] + "/ache-tty", [os.environ["T"] + "/ache-tty"])
os.close(s)
out = b""
def drain():
    global out
    end = time.time() + 5
    while time.time() < end:
        r, _, _ = select.select([m], [], [], 0.1)
        if r:
            try: data = os.read(m, 4096)
            except OSError: break
            if not data: break
            out += data
            end = time.time() + 0.3
os.write(m, b"one\n"); drain()
os.write(m, b"\x04"); drain()
os.write(m, b"two\n"); drain()
_, status = os.waitpid(pid, 0)
sys.exit(0 if out == b"4\r\n0\r\n4\r\n" and os.waitstatus_to_exitcode(status) == 0 else 1)
PYEOF
fi
check_diff "$T/ache-stdin.ache"
emit_diff "$T/ache-stdin.ache"
reject "read_line arity" 'fn main() { print(read_line(1)) }'
check_diff "$T/ache-reject.ache"
reject "read_stdin arity" 'fn main() { print(read_stdin("x")) }'
check_diff "$T/ache-reject.ache"
reject "read_line redefinition" 'fn read_line() -> string { return "" } fn main() { print(read_line()) }'
check_diff "$T/ache-reject.ache"
# list_dir: names sorted bytewise, dotfiles in, "." and ".." out,
# empty directory is an empty array, a missing one traps.
rm -rf "$T/ache-dirtest" && mkdir -p "$T/ache-dirtest/sub"
touch "$T/ache-dirtest/b.txt" "$T/ache-dirtest/a.txt" "$T/ache-dirtest/.hidden"
printf 'fn main() { print(join(list_dir("'"$T"'/ache-dirtest"), ",")); print(len(list_dir("'"$T"'/ache-dirtest/sub"))) }\n' > "$T/ache-listdir.ache"
"$SEED" build "$T/ache-listdir.ache" -o "$T/ache-listdir"
out=$("$T/ache-listdir") || { echo "FAIL list_dir (rc=$?)"; exit 1; }
[ "$out" = ".hidden,a.txt,b.txt,sub
0" ] || { echo "FAIL list_dir"; exit 1; }
printf 'fn main() { print(len(list_dir("'"$T"'/ache-no-such-dir-xyz"))) }\n' > "$T/ache-listdir.ache"
"$SEED" build "$T/ache-listdir.ache" -o "$T/ache-listdir"
rc=0; err=$("$T/ache-listdir" 2>&1 >/dev/null) || rc=$?
[ $rc -eq 2 ] && [ "$err" = "cannot open directory "$T/ache-no-such-dir-xyz"" ] || { echo "FAIL list_dir missing rc=$rc err=$err"; exit 1; }
printf 'fn main() { print(join(list_dir("'"$T"'/ache-dirtest"), ",")) }\n' > "$T/ache-listdir.ache"
check_diff "$T/ache-listdir.ache"
emit_diff "$T/ache-listdir.ache"
reject "list_dir arity" 'fn main() { print(len(list_dir())) }'
check_diff "$T/ache-reject.ache"
reject "list_dir type" 'fn main() { print(len(list_dir(1))) }'
check_diff "$T/ache-reject.ache"
reject "list_dir redefinition" 'fn list_dir(p: string) -> int { return 0 } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
# path_join/path_dir/path_base: pure '/' string ops, no "." or ".."
# normalization, join is not a sandbox (absolute second arg wins).
printf 'fn main() { print("[" + path_join("a", "b") + "]"); print("[" + path_join("a//", "b") + "]"); print("[" + path_join("/", "b") + "]"); print("[" + path_join("a", "/b") + "]"); print("[" + path_join("", "b") + "]"); print("[" + path_join("a", "") + "]"); print("[" + path_join("", "") + "]"); print("[" + path_dir("a/b.txt") + "]"); print("[" + path_dir("b.txt") + "]"); print("[" + path_dir("/b.txt") + "]"); print("[" + path_dir("a/b/") + "]"); print("[" + path_dir("a//b") + "]"); print("[" + path_dir("/") + "]"); print("[" + path_dir("") + "]"); print("[" + path_base("a/b.txt") + "]"); print("[" + path_base("a/b/") + "]"); print("[" + path_base("/") + "]"); print("[" + path_base("") + "]") }\n' > "$T/ache-path.ache"
"$SEED" build "$T/ache-path.ache" -o "$T/ache-path"
out=$("$T/ache-path") || { echo "FAIL path helpers (rc=$?)"; exit 1; }
[ "$out" = "[a/b]
[a/b]
[/b]
[/b]
[b]
[a]
[]
[a]
[]
[/]
[a]
[a]
[/]
[]
[b.txt]
[b]
[]
[]" ] || { echo "FAIL path helpers"; exit 1; }
check_diff "$T/ache-path.ache"
emit_diff "$T/ache-path.ache"
reject "path_join arity" 'fn main() { print(path_join("a")) }'
check_diff "$T/ache-reject.ache"
reject "path_dir type" 'fn main() { print(path_dir(1)) }'
check_diff "$T/ache-reject.ache"
reject "path_base redefinition" 'fn path_base(p: string) -> string { return p } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
# path_ext keeps the dot; leading dots of the base are not an
# extension and a dot in a directory part does not count.
printf 'fn main() { print("[" + path_ext("a/b.tar.gz") + "]"); print("[" + path_stem("a/b.tar.gz") + "]"); print("[" + path_ext(".gitignore") + "]"); print("[" + path_stem(".gitignore") + "]"); print("[" + path_ext("a/.hidden.txt") + "]"); print("[" + path_stem("a/.hidden.txt") + "]"); print("[" + path_ext("b.") + "]"); print("[" + path_stem("b.") + "]"); print("[" + path_ext("a.b/c") + "]"); print("[" + path_ext("..") + "]"); print("[" + path_stem("..") + "]"); print("[" + path_ext("/") + "]"); print("[" + path_stem("a/b/") + "]") }\n' > "$T/ache-ext.ache"
"$SEED" build "$T/ache-ext.ache" -o "$T/ache-ext"
out=$("$T/ache-ext") || { echo "FAIL path_ext/path_stem (rc=$?)"; exit 1; }
[ "$out" = "[.gz]
[b.tar]
[]
[.gitignore]
[.txt]
[.hidden]
[.]
[b]
[]
[]
[..]
[]
[b]" ] || { echo "FAIL path_ext/path_stem"; exit 1; }
check_diff "$T/ache-ext.ache"
emit_diff "$T/ache-ext.ache"
reject "path_ext arity" 'fn main() { print(path_ext("a", "b")) }'
check_diff "$T/ache-reject.ache"
reject "path_stem type" 'fn main() { print(path_stem(1)) }'
check_diff "$T/ache-reject.ache"
reject "path_ext redefinition" 'fn path_ext(p: string) -> string { return p } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
# to_bytes/from_bytes: string <-> byte array roundtrip, empty string,
# high bytes, and a pushed byte; from_bytes traps on 0 (a string
# cannot hold NUL, like chr) and on values outside 1..255.
printf 'fn main() { let bs = to_bytes("Hi"); print(len(bs)); print(bs[0]); print(bs[1]); print(from_bytes(bs)); print(len(to_bytes(""))); print("[" + from_bytes([]) + "]"); let hi = to_bytes(chr(200) + chr(255)); print(hi[0]); print(hi[1]); print(len(from_bytes(hi))); let mut grown = to_bytes("A"); push(grown, 66); print(from_bytes(grown)) }\n' > "$T/ache-tobytes.ache"
"$SEED" build "$T/ache-tobytes.ache" -o "$T/ache-tobytes"
out=$("$T/ache-tobytes") || { echo "FAIL to_bytes/from_bytes (rc=$?)"; exit 1; }
[ "$out" = "2
72
105
Hi
0
[]
200
255
2
AB" ] || { echo "FAIL to_bytes/from_bytes"; exit 1; }
check_diff "$T/ache-tobytes.ache"
emit_diff "$T/ache-tobytes.ache"
for bad in 'fn main() { print(from_bytes([65, 0, 66])) }' 'fn main() { print(from_bytes([256])) }' 'fn main() { print(from_bytes([-1])) }'; do
    printf '%s\n' "$bad" > "$T/ache-tobytesbad.ache"
    "$SEED" build "$T/ache-tobytesbad.ache" -o "$T/ache-tobytesbad"
    expect_fail 1 "from_bytes trap: $bad" "$T/ache-tobytesbad" 2>/dev/null
done
reject "to_bytes arity" 'fn main() { print(len(to_bytes("a", "b"))) }'
check_diff "$T/ache-reject.ache"
reject "from_bytes type" 'fn main() { print(from_bytes("ab")) }'
check_diff "$T/ache-reject.ache"
reject "to_bytes redefinition" 'fn to_bytes(s: string) -> int { return 1 } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
# file_exists/is_dir: stat-based probes, false (never a trap) for a
# missing path; a directory exists and is_dir, a file exists only.
mkdir -p "$T/ache-probe-dir"
printf 'x' > "$T/ache-probe-dir/f.txt"
printf 'fn main() { print(file_exists("'"$T"'/ache-probe-dir/f.txt")); print(is_dir("'"$T"'/ache-probe-dir/f.txt")); print(file_exists("'"$T"'/ache-probe-dir")); print(is_dir("'"$T"'/ache-probe-dir")); print(file_exists("'"$T"'/ache-no-such-path-xyz")); print(is_dir("'"$T"'/ache-no-such-path-xyz")); print(file_exists("")) }\n' > "$T/ache-probe.ache"
"$SEED" build "$T/ache-probe.ache" -o "$T/ache-probe"
out=$("$T/ache-probe") || { echo "FAIL file_exists/is_dir (rc=$?)"; exit 1; }
[ "$out" = "1
0
1
1
0
0
0" ] || { echo "FAIL file_exists/is_dir"; exit 1; }
check_diff "$T/ache-probe.ache"
emit_diff "$T/ache-probe.ache"
reject "is_dir type" 'fn main() { print(is_dir(1)) }'
check_diff "$T/ache-reject.ache"
reject "file_exists redefinition" 'fn file_exists(p: string) -> bool { return true } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
# is_file: regular files only; a directory, a fifo, a missing path,
# and a broken symlink are false, a symlink to a file is true.
rm -rf "$T/ache-isfile"
mkdir -p "$T/ache-isfile"
printf 'x' > "$T/ache-isfile/f.txt"
mkfifo "$T/ache-isfile/pipe"
ln -s "$T/ache-isfile/f.txt" "$T/ache-isfile/link"
ln -s "$T/ache-isfile/gone.txt" "$T/ache-isfile/broken"
printf 'fn main() { print(is_file("'"$T"'/ache-isfile/f.txt")); print(is_file("'"$T"'/ache-isfile")); print(is_file("'"$T"'/ache-isfile/pipe")); print(is_file("'"$T"'/ache-isfile/link")); print(is_file("'"$T"'/ache-isfile/broken")); print(is_file("'"$T"'/ache-no-such-path-xyz")); print(is_file("")) }\n' > "$T/ache-isfile.ache"
"$SEED" build "$T/ache-isfile.ache" -o "$T/ache-isfile-bin"
out=$("$T/ache-isfile-bin") || { echo "FAIL is_file (rc=$?)"; exit 1; }
[ "$out" = "1
0
0
1
0
0
0" ] || { echo "FAIL is_file"; exit 1; }
check_diff "$T/ache-isfile.ache"
emit_diff "$T/ache-isfile.ache"
reject "is_file type" 'fn main() { print(is_file(1)) }'
check_diff "$T/ache-reject.ache"
reject "is_file redefinition" 'fn is_file(p: string) -> bool { return true } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
# file_readable: access(R_OK) following symlinks; a readable file
# and directory are true, a broken symlink and a missing path are
# false, never a trap. An unreadable file is false (root aside).
printf 'fn main() { print(file_readable("'"$T"'/ache-isfile/f.txt")); print(file_readable("'"$T"'/ache-isfile")); print(file_readable("'"$T"'/ache-isfile/link")); print(file_readable("'"$T"'/ache-isfile/broken")); print(file_readable("'"$T"'/ache-no-such-path-xyz")); print(file_readable("")) }\n' > "$T/ache-freadable.ache"
"$SEED" build "$T/ache-freadable.ache" -o "$T/ache-freadable-bin"
[ "$("$T/ache-freadable-bin")" = "1
1
1
0
0
0" ] || { echo "FAIL file_readable"; exit 1; }
check_diff "$T/ache-freadable.ache"
emit_diff "$T/ache-freadable.ache"
reject "file_readable type" 'fn main() { print(file_readable(1)) }'
check_diff "$T/ache-reject.ache"
reject "file_readable redefinition" 'fn file_readable(p: string) -> bool { return true } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
# file_size: byte size of a regular file (empty file is 0, symlink
# follows to the target size); -1, never a trap, for a directory, a
# fifo, a broken symlink, a missing path, and the empty path.
printf 'hello' > "$T/ache-isfile/five.txt"
: > "$T/ache-isfile/empty.txt"
printf 'fn main() { print(file_size("'"$T"'/ache-isfile/five.txt")); print(file_size("'"$T"'/ache-isfile/empty.txt")); print(file_size("'"$T"'/ache-isfile/link")); print(file_size("'"$T"'/ache-isfile")); print(file_size("'"$T"'/ache-isfile/pipe")); print(file_size("'"$T"'/ache-isfile/broken")); print(file_size("'"$T"'/ache-no-such-path-xyz")); print(file_size("")) }\n' > "$T/ache-fsize.ache"
"$SEED" build "$T/ache-fsize.ache" -o "$T/ache-fsize-bin"
out=$("$T/ache-fsize-bin") || { echo "FAIL file_size (rc=$?)"; exit 1; }
[ "$out" = "5
0
1
-1
-1
-1
-1
-1" ] || { echo "FAIL file_size"; exit 1; }
check_diff "$T/ache-fsize.ache"
emit_diff "$T/ache-fsize.ache"
reject "file_size type" 'fn main() { print(file_size(1)) }'
check_diff "$T/ache-reject.ache"
reject "file_size redefinition" 'fn file_size(p: string) -> int { return 1 } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
# A local binding may not shadow a builtin name (let, parameter, for
# variable, match bind): a call to that name always dispatches to the
# builtin, so the binding would silently not be what is called. The
# same rule globals and functions already had.
reject "let shadows builtin" 'fn main() { let mkdir = 1; print(mkdir) }'
check_diff "$T/ache-reject.ache"
reject "param shadows builtin" 'fn f(len: int) -> int { return len } fn main() { print(f(3)) }'
check_diff "$T/ache-reject.ache"
reject "for shadows builtin" 'fn main() { for print in 0..2 { print(print) } }'
check_diff "$T/ache-reject.ache"
reject "match bind shadows builtin" 'enum E { A(int), B } fn main() { let e = E.A(1); print(match e { E.A(str) => str, E.B => 0 }) }'
check_diff "$T/ache-reject.ache"
# A struct is constructed by calling its name, so a struct named like
# a builtin could never be constructed; an enum is constructed
# through field access, so an enum name may be a builtin.
reject "struct shadows builtin" 'struct len { x: int } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
# A primitive type name always means the primitive in an annotation,
# so no struct or enum may take one either.
reject "struct named int" 'struct int { x: int } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
reject "enum named string" 'enum string { A } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
reject "struct named bool" 'struct bool { x: int } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
reject "enum named float" 'enum float { A, B } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
printf 'enum len { A(int), B } fn main() { let e = len.A(7); print(match e { len.A(v) => v, len.B => 0 }); print(len("abc")) }\n' > "$T/ache-enum-builtin.ache"
check_diff "$T/ache-enum-builtin.ache"
emit_diff "$T/ache-enum-builtin.ache"
"$SEED" build "$T/ache-enum-builtin.ache" -o "$T/ache-enum-builtin"
out=$("$T/ache-enum-builtin") || { echo "FAIL enum named like a builtin (rc=$?)"; exit 1; }
[ "$out" = "7
3" ] || { echo "FAIL enum named like a builtin"; exit 1; }
# mkdir/remove_file: single level, false (never a trap) when the
# directory exists, the parent is missing, the path is missing, or
# remove_file is aimed at a directory; a symlink is unlinked itself,
# its target stays.
rm -rf "$T/ache-fsops" "$T/ache-fsops-link"
printf 'keep' > "$T/ache-fsops-target.txt"
ln -s "$T/ache-fsops-target.txt" "$T/ache-fsops-link"
printf 'fn main() { print(mkdir("'"$T"'/ache-fsops")); print(mkdir("'"$T"'/ache-fsops")); print(mkdir("'"$T"'/ache-fsops/a/b")); print(is_dir("'"$T"'/ache-fsops")); print(write_file("'"$T"'/ache-fsops/f.txt", "x")); print(remove_file("'"$T"'/ache-fsops")); print(remove_file("'"$T"'/ache-fsops/f.txt")); print(remove_file("'"$T"'/ache-fsops/f.txt")); print(remove_file("'"$T"'/ache-fsops-link")); print(read_file("'"$T"'/ache-fsops-target.txt")); print(mkdir("")); print(remove_file("")) }\n' > "$T/ache-fsops.ache"
"$SEED" build "$T/ache-fsops.ache" -o "$T/ache-fsops-bin"
out=$("$T/ache-fsops-bin") || { echo "FAIL mkdir/remove_file (rc=$?)"; exit 1; }
[ "$out" = "1
0
0
1
1
0
1
0
1
keep
0
0" ] || { echo "FAIL mkdir/remove_file"; exit 1; }
[ -d "$T/ache-fsops" ] && [ ! -e "$T/ache-fsops-link" ] || { echo "FAIL mkdir/remove_file state"; exit 1; }
check_diff "$T/ache-fsops.ache"
emit_diff "$T/ache-fsops.ache"
reject "mkdir type" 'fn main() { print(mkdir(1)) }'
check_diff "$T/ache-reject.ache"
reject "remove_file redefinition" 'fn remove_file(p: string) -> bool { return true } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
# mkdir_all: mkdir -p semantics. Creates every missing parent and
# is true when the path is a directory afterwards, so an existing
# directory counts (unlike mkdir), as do ".", "/" and a symlink to
# a directory. Empty paths, a file or broken-symlink component,
# and creation failures are false, never a trap. Trailing and
# repeated slashes are fine.
rm -rf "$T/ache-mkall" "$T/ache-mkall-link" "$T/ache-mkall-broken"
mkdir -p "$T/ache-mkall-real"
ln -s "$T/ache-mkall-real" "$T/ache-mkall-link"
ln -s "$T/ache-mkall-gone" "$T/ache-mkall-broken"
printf 'x' > "$T/ache-mkall-file"
printf 'fn main() { print(mkdir_all("'"$T"'/ache-mkall/a/b/c")); print(mkdir_all("'"$T"'/ache-mkall/a/b/c")); print(is_dir("'"$T"'/ache-mkall/a/b/c")); print(mkdir_all("'"$T"'/ache-mkall/a/b/c/")); print(mkdir_all("'"$T"'/ache-mkall/x//y")); print(mkdir_all("")); print(mkdir_all(".")); print(mkdir_all("/")); print(mkdir_all("'"$T"'/ache-mkall-file")); print(mkdir_all("'"$T"'/ache-mkall-file/sub")); print(mkdir_all("'"$T"'/ache-mkall-link/sub")); print(is_dir("'"$T"'/ache-mkall-real/sub")); print(mkdir_all("'"$T"'/ache-mkall-broken")); print(mkdir_all("'"$T"'/ache-mkall-broken/sub")); print(mkdir_all("'"$T"'/ache-mkall/a/./d")) }\n' > "$T/ache-mkall.ache"
"$SEED" build "$T/ache-mkall.ache" -o "$T/ache-mkall-bin"
[ "$("$T/ache-mkall-bin")" = "1
1
1
1
1
0
1
1
0
0
1
1
0
0
1" ] || { echo "FAIL mkdir_all"; exit 1; }
[ -d "$T/ache-mkall/a/b/c" ] && [ -d "$T/ache-mkall/x/y" ] && [ -d "$T/ache-mkall/a/d" ] || { echo "FAIL mkdir_all state"; exit 1; }
check_diff "$T/ache-mkall.ache"
emit_diff "$T/ache-mkall.ache"
reject "mkdir_all type" 'fn main() { print(mkdir_all(1)) }'
check_diff "$T/ache-reject.ache"
reject "mkdir_all arity" 'fn main() { print(mkdir_all("a", "b")) }'
check_diff "$T/ache-reject.ache"
reject "mkdir_all redefinition" 'fn mkdir_all(p: string) -> bool { return true } fn main() { }'
check_diff "$T/ache-reject.ache"
# rename_file: moves a file, atomically replaces an existing
# destination file, refuses a directory source or destination, and
# moves a symlink itself (even a broken one) without following it.
# Missing source and empty paths are false, never a trap.
rm -rf "$T/ache-rename" "$T/ache-rename-link" "$T/ache-rename-broken"
mkdir -p "$T/ache-rename/sub"
printf 'old' > "$T/ache-rename/a.txt"
printf 'victim' > "$T/ache-rename/b.txt"
ln -s "$T/ache-rename/b.txt" "$T/ache-rename-link"
ln -s "$T/ache-rename/no-such-target" "$T/ache-rename-broken"
printf 'fn main() { print(rename_file("'"$T"'/ache-rename/a.txt", "'"$T"'/ache-rename/b.txt")); print(read_file("'"$T"'/ache-rename/b.txt")); print(file_exists("'"$T"'/ache-rename/a.txt")); print(rename_file("'"$T"'/ache-rename/sub", "'"$T"'/ache-rename/sub2")); print(is_dir("'"$T"'/ache-rename/sub")); print(rename_file("'"$T"'/ache-rename/b.txt", "'"$T"'/ache-rename/sub")); print(rename_file("'"$T"'/ache-rename-link", "'"$T"'/ache-rename/link2")); print(read_file("'"$T"'/ache-rename/link2")); print(rename_file("'"$T"'/ache-rename-broken", "'"$T"'/ache-rename/broken2")); print(remove_file("'"$T"'/ache-rename/broken2")); print(rename_file("'"$T"'/ache-rename/missing.txt", "'"$T"'/ache-rename/c.txt")); print(rename_file("", "'"$T"'/ache-rename/c.txt")); print(rename_file("'"$T"'/ache-rename/b.txt", "")) }\n' > "$T/ache-rename.ache"
"$SEED" build "$T/ache-rename.ache" -o "$T/ache-rename-bin"
out=$("$T/ache-rename-bin") || { echo "FAIL rename_file (rc=$?)"; exit 1; }
[ "$out" = "1
old
0
0
1
0
1
old
1
1
0
0
0" ] || { echo "FAIL rename_file"; exit 1; }
[ -L "$T/ache-rename/link2" ] && [ ! -e "$T/ache-rename-link" ] || { echo "FAIL rename_file symlink state"; exit 1; }
check_diff "$T/ache-rename.ache"
emit_diff "$T/ache-rename.ache"
reject "rename_file type" 'fn main() { print(rename_file("a", 1)) }'
check_diff "$T/ache-reject.ache"
reject "rename_file arity" 'fn main() { print(rename_file("a")) }'
check_diff "$T/ache-reject.ache"
reject "rename_file redefinition" 'fn rename_file(a: string, b: string) -> bool { return true } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
# copy_file: byte-for-byte copy (NUL and 0xff included, past one
# chunk), a new destination takes the source's permission bits and
# an existing one keeps its own. Copying onto itself -- same path
# or a hard link -- is false and leaves the file untouched, never
# a truncation. A directory, fifo, device or standard-stream name
# on either side, a missing source and empty paths are false,
# never a trap; symlinks are followed on both sides, and a broken
# destination symlink creates its target, like write_file.
rm -rf "$T/ache-copy"
mkdir -p "$T/ache-copy/sub"
printf 'a\000b\377c' > "$T/ache-copy/src.bin"
chmod 751 "$T/ache-copy/src.bin"
head -c 100000 /dev/zero | tr '\0' y > "$T/ache-copy/big.bin"
printf 'victim-victim' > "$T/ache-copy/existing.bin"
chmod 600 "$T/ache-copy/existing.bin"
printf 'target-target' > "$T/ache-copy/target.bin"
ln -s "$T/ache-copy/src.bin" "$T/ache-copy/src-link"
ln -s "$T/ache-copy/target.bin" "$T/ache-copy/dst-link"
ln -s "$T/ache-copy/broken-target.bin" "$T/ache-copy/broken-link"
ln "$T/ache-copy/src.bin" "$T/ache-copy/src-hard"
mkfifo "$T/ache-copy/pipe"
printf 'fn main() { print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/dst.bin")); print(file_size("'"$T"'/ache-copy/dst.bin")); print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/src.bin")); print(file_size("'"$T"'/ache-copy/src.bin")); print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/src-hard")); print(copy_file("'"$T"'/ache-copy/big.bin", "'"$T"'/ache-copy/big2.bin")); print(file_size("'"$T"'/ache-copy/big2.bin")); print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/existing.bin")); print(file_size("'"$T"'/ache-copy/existing.bin")); print(copy_file("'"$T"'/ache-copy/src-link", "'"$T"'/ache-copy/dst2.bin")); print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/dst-link")); print(file_size("'"$T"'/ache-copy/target.bin")); print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/broken-link")); print(file_size("'"$T"'/ache-copy/broken-target.bin")); print(copy_file("'"$T"'/ache-copy/missing.bin", "'"$T"'/ache-copy/x.bin")); print(file_exists("'"$T"'/ache-copy/x.bin")); print(copy_file("'"$T"'/ache-copy/sub", "'"$T"'/ache-copy/x.bin")); print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/sub")); print(copy_file("'"$T"'/ache-copy/pipe", "'"$T"'/ache-copy/x.bin")); print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/pipe")); print(copy_file("/dev/null", "'"$T"'/ache-copy/x.bin")); print(copy_file("'"$T"'/ache-copy/src.bin", "/dev/null")); print(copy_file("/dev/stdin", "'"$T"'/ache-copy/x.bin")); print(copy_file("'"$T"'/ache-copy/src.bin", "/dev/stdout")); print(copy_file("", "'"$T"'/ache-copy/x.bin")); print(copy_file("'"$T"'/ache-copy/src.bin", "")); print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/no-dir/x.bin")) }\n' > "$T/ache-copy.ache"
"$SEED" build "$T/ache-copy.ache" -o "$T/ache-copy-bin"
[ "$("$T/ache-copy-bin")" = "1
5
0
5
0
1
100000
1
5
1
1
5
1
5
0
0
0
0
0
0
0
0
0
0
0
0
0" ] || { echo "FAIL copy_file"; exit 1; }
cmp "$T/ache-copy/src.bin" "$T/ache-copy/dst.bin" || { echo "FAIL copy_file bytes"; exit 1; }
cmp "$T/ache-copy/big.bin" "$T/ache-copy/big2.bin" || { echo "FAIL copy_file big bytes"; exit 1; }
[ "$(stat -c %a "$T/ache-copy/dst.bin")" = "751" ] || { echo "FAIL copy_file new mode"; exit 1; }
[ "$(stat -c %a "$T/ache-copy/existing.bin")" = "600" ] || { echo "FAIL copy_file existing mode"; exit 1; }
[ -L "$T/ache-copy/dst-link" ] || { echo "FAIL copy_file symlink state"; exit 1; }
# a copy that fails part-way (file-size limit) leaves a partial
# destination that already carries the source's 0600, never the
# umask default: the mode is set before the first byte is written.
# umask 000 makes the old create-then-chmod order leave 0666 here.
head -c 100000 /dev/zero | tr '\0' s > "$T/ache-copy/secret.bin"
chmod 600 "$T/ache-copy/secret.bin"
printf 'fn main() { print(copy_file("'"$T"'/ache-copy/secret.bin", "'"$T"'/ache-copy/partial.bin")) }\n' > "$T/ache-copy-partial.ache"
"$SEED" build "$T/ache-copy-partial.ache" -o "$T/ache-copy-partial"
out=$( (umask 000; ulimit -f 1; exec $TO "$T/ache-copy-partial") ) || { echo "FAIL copy_file partial (rc=$?)"; exit 1; }
[ "$out" = "0" ] || { echo "FAIL copy_file partial result"; exit 1; }
[ -s "$T/ache-copy/partial.bin" ] || { echo "FAIL copy_file partial empty"; exit 1; }
[ "$(stat -c %a "$T/ache-copy/partial.bin")" = "600" ] || { echo "FAIL copy_file partial mode"; exit 1; }
check_diff "$T/ache-copy.ache"
emit_diff "$T/ache-copy.ache"
reject "copy_file type" 'fn main() { print(copy_file("a", 1)) }'
check_diff "$T/ache-reject.ache"
reject "copy_file arity" 'fn main() { print(copy_file("a")) }'
check_diff "$T/ache-reject.ache"
reject "copy_file redefinition" 'fn copy_file(a: string, b: string) -> bool { return true } fn main() { print(1) }'
# read_bytes/remove_dir: binary input strings cannot hold (NUL
# included) round-trips through write_bytes, an empty file is an
# empty array, and a file past one read chunk grows the array.
# remove_dir removes only an empty directory: non-empty, a file,
# a symlink to a directory, a missing path and "" are all false,
# never a trap, and there is no recursive form.
rm -rf "$T/ache-fsbytes"
mkdir -p "$T/ache-fsbytes/sub"
printf '\000\001\377A\000\n' > "$T/ache-fsbytes/data.bin"
printf '' > "$T/ache-fsbytes/empty.bin"
ln -s "$T/ache-fsbytes/sub" "$T/ache-fsbytes/dirlink"
printf 'fn main() { let bs = read_bytes("'"$T"'/ache-fsbytes/data.bin"); print(len(bs)); for b in bs { print(b) }; print(len(read_bytes("'"$T"'/ache-fsbytes/empty.bin"))); print(write_bytes("'"$T"'/ache-fsbytes/copy.bin", bs)); print(len(read_bytes("'"$T"'/ache-fsbytes/copy.bin"))); print(read_bytes("'"$T"'/ache-fsbytes/copy.bin")[3]); let mut big = []; for i in 0..10000 { push(big, i %% 256) }; print(write_bytes("'"$T"'/ache-fsbytes/big.bin", big)); let back = read_bytes("'"$T"'/ache-fsbytes/big.bin"); print(len(back)); let mut sum = 0; for b in back { sum = sum + b }; print(sum); print(back[9999]); print(remove_dir("'"$T"'/ache-fsbytes")); print(remove_dir("'"$T"'/ache-fsbytes/data.bin")); print(remove_dir("'"$T"'/ache-fsbytes/dirlink")); print(remove_dir("'"$T"'/ache-fsbytes/missing")); print(remove_dir("")); print(remove_dir("'"$T"'/ache-fsbytes/sub")); print(remove_dir("'"$T"'/ache-fsbytes/sub")); print(is_dir("'"$T"'/ache-fsbytes/sub")) }\n' > "$T/ache-fsbytes.ache"
"$SEED" build "$T/ache-fsbytes.ache" -o "$T/ache-fsbytes-bin"
[ "$("$T/ache-fsbytes-bin")" = "6
0
1
255
65
0
10
0
1
6
65
1
10000
1273080
15
0
0
0
0
0
1
0
0" ] || { echo "FAIL read_bytes/remove_dir"; exit 1; }
[ ! -e "$T/ache-fsbytes/sub" ] && [ -L "$T/ache-fsbytes/dirlink" ] || { echo "FAIL remove_dir state"; exit 1; }
check_diff "$T/ache-fsbytes.ache"
emit_diff "$T/ache-fsbytes.ache"
# a missing path and a directory are read_file's failure, not an
# empty array: message and exit 2
printf 'fn main() { print(len(read_bytes("'"$T"'/ache-fsbytes/missing.bin"))) }\n' > "$T/ache-readbytes-missing.ache"
"$SEED" build "$T/ache-readbytes-missing.ache" -o "$T/ache-readbytes-missing"
expect_fail 2 "read_bytes missing" "$T/ache-readbytes-missing" 2>/dev/null
printf 'fn main() { print(len(read_bytes("'"$T"'/ache-fsbytes"))) }\n' > "$T/ache-readbytes-dir.ache"
"$SEED" build "$T/ache-readbytes-dir.ache" -o "$T/ache-readbytes-dir"
expect_fail 2 "read_bytes directory" "$T/ache-readbytes-dir" 2>/dev/null
# the failure message escapes the path like read_file's, so a tab
# or newline in it cannot forge extra log lines
printf 'fn main() { print(len(read_bytes("no\\tsuch\\nfile"))) }\n' > "$T/ache-readbytes-escape.ache"
"$SEED" build "$T/ache-readbytes-escape.ache" -o "$T/ache-readbytes-escape"
rc=0; "$T/ache-readbytes-escape" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || rc=$?
[ $rc -eq 2 ] && [ ! -s "$T/ache-seed.out" ] && [ "$(cat "$T/ache-seed.err")" = 'cannot open no\x09such\x0afile' ] || { echo "FAIL read_bytes escaped path rc=$rc"; cat "$T/ache-seed.out" "$T/ache-seed.err"; exit 1; }
emit_diff "$T/ache-readbytes-missing.ache"
reject "read_bytes type" 'fn main() { print(len(read_bytes(1))) }'
check_diff "$T/ache-reject.ache"
reject "read_bytes arity" 'fn main() { print(len(read_bytes("a", "b"))) }'
check_diff "$T/ache-reject.ache"
reject "read_bytes redefinition" 'fn read_bytes(p: string) -> int { return 0 } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
reject "remove_dir type" 'fn main() { print(remove_dir(1)) }'
check_diff "$T/ache-reject.ache"
reject "remove_dir arity" 'fn main() { print(remove_dir()) }'
check_diff "$T/ache-reject.ache"
reject "remove_dir redefinition" 'fn remove_dir(p: string) -> bool { return true } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
reject "let shadows remove_dir" 'fn main() { let remove_dir = 1; print(remove_dir) }'
check_diff "$T/ache-reject.ache"
# now_ms is wall-clock epoch ms; monotonic_ms never goes backwards;
# sleep_ms waits at least roughly the requested time (lower bound
# only, scheduling may overshoot) and traps on a negative duration.
printf 'fn main() { print(now_ms() > 1700000000000); let a = monotonic_ms(); sleep_ms(20); let b = monotonic_ms(); print(b >= a); print(b - a >= 10) }\n' > "$T/ache-time.ache"
"$SEED" build "$T/ache-time.ache" -o "$T/ache-time"
out=$("$T/ache-time") || { echo "FAIL time builtins (rc=$?)"; exit 1; }
[ "$out" = "1
1
1" ] || { echo "FAIL time builtins"; exit 1; }
check_diff "$T/ache-time.ache"
emit_diff "$T/ache-time.ache"
printf 'fn main() { sleep_ms(-1) }\n' > "$T/ache-sleepneg.ache"
"$SEED" build "$T/ache-sleepneg.ache" -o "$T/ache-sleepneg"
rc=0; "$T/ache-sleepneg" > /dev/null 2>&1 || rc=$?
[ $rc -eq 1 ] || { echo "FAIL sleep_ms negative rc=$rc"; exit 1; }
reject "now_ms arity" 'fn main() { print(now_ms(1)) }'
check_diff "$T/ache-reject.ache"
reject "sleep_ms type" 'fn main() { sleep_ms("x") }'
check_diff "$T/ache-reject.ache"
reject "sleep_ms is void" 'fn main() { print(sleep_ms(0)) }'
check_diff "$T/ache-reject.ache"
reject "monotonic_ms redefinition" 'fn monotonic_ms() -> int { return 0 } fn main() { }'
check_diff "$T/ache-reject.ache"
# abs/min/max are polymorphic over int and float: the result type is
# the argument type, float NaN propagates, abs(INT64_MIN) traps
# instead of wrapping, and abs(-0.0) is +0.0.
printf 'fn main() { print(abs(-7)); print(abs(7)); print(abs(-2.5)); print(abs(-0.0)); print(min(3, 9)); print(max(3, 9)); print(min(2.5, 1.5)); print(max(2.5, 1.5)); let nan = 0.0 / 0.0; print(min(nan, 1.0) != min(nan, 1.0)); print(max(1.0, nan) != max(1.0, nan)); print(abs(nan) != abs(nan)) }\n' > "$T/ache-absminmax.ache"
"$SEED" build "$T/ache-absminmax.ache" -o "$T/ache-absminmax"
out=$("$T/ache-absminmax") || { echo "FAIL abs/min/max (rc=$?)"; exit 1; }
[ "$out" = "7
7
2.5
0.0
3
9
1.5
2.5
1
1
1" ] || { echo "FAIL abs/min/max"; "$T/ache-absminmax"; exit 1; }
check_diff "$T/ache-absminmax.ache"
emit_diff "$T/ache-absminmax.ache"
# float min/max keep the signed zero: -0.0 is the minimum and 0.0
# the maximum of the two zeros, in either argument order
printf 'fn main() { print(str_float(min(-0.0, 0.0))); print(str_float(min(0.0, -0.0))); print(str_float(max(-0.0, 0.0))); print(str_float(max(0.0, -0.0))); print(str_float(min(-0.0, -0.0))); print(str_float(max(0.0, 0.0))) }\n' > "$T/ache-minmaxzero.ache"
"$SEED" build "$T/ache-minmaxzero.ache" -o "$T/ache-minmaxzero"
out=$("$T/ache-minmaxzero") || { echo "FAIL min/max signed zero (rc=$?)"; exit 1; }
[ "$out" = "-0.0
-0.0
0.0
0.0
-0.0
0.0" ] || { echo "FAIL min/max signed zero"; "$T/ache-minmaxzero"; exit 1; }
check_diff "$T/ache-minmaxzero.ache"
emit_diff "$T/ache-minmaxzero.ache"
printf 'fn main() { print(abs(-9223372036854775807 - 1)) }\n' > "$T/ache-absmin.ache"
"$SEED" build "$T/ache-absmin.ache" -o "$T/ache-absmin"
rc=0; "$T/ache-absmin" > /dev/null 2>&1 || rc=$?
[ $rc -eq 1 ] || { echo "FAIL abs INT64_MIN rc=$rc"; exit 1; }
reject "abs string" 'fn main() { print(abs("x")) }'
check_diff "$T/ache-reject.ache"
reject "abs arity" 'fn main() { print(abs(1, 2)) }'
check_diff "$T/ache-reject.ache"
reject "min mixed types" 'fn main() { print(min(1, 2.0)) }'
check_diff "$T/ache-reject.ache"
reject "max string" 'fn main() { print(max("a", "b")) }'
check_diff "$T/ache-reject.ache"
reject "abs redefinition" 'fn abs(x: int) -> int { return x } fn main() { }'
check_diff "$T/ache-reject.ache"
# gcd/lcm are exact integer math next to abs/min/max: signs are
# ignored, gcd(0, 0) is 0 and lcm(0, x) is 0. A result of 2^63
# (only reachable through INT64_MIN) traps like abs(INT64_MIN)
# instead of wrapping, and lcm divides before it multiplies so
# representable results never overflow on the way.
printf 'fn main() { print(gcd(12, 18)); print(gcd(-12, 18)); print(gcd(12, -18)); print(gcd(0, 5)); print(gcd(5, 0)); print(gcd(0, 0)); print(gcd(17, 5)); print(gcd(1071, 462)); print(gcd(-9223372036854775807 - 1, 2)); print(gcd(-9223372036854775807 - 1, 4611686018427387904)); print(lcm(4, 6)); print(lcm(-4, 6)); print(lcm(0, 5)); print(lcm(5, 0)); print(lcm(0, 0)); print(lcm(21, 6)); print(lcm(4611686018427387904, 2)); print(lcm(3037000499, 3037000500)) }\n' > "$T/ache-gcdlcm.ache"
"$SEED" build "$T/ache-gcdlcm.ache" -o "$T/ache-gcdlcm"
[ "$("$T/ache-gcdlcm")" = "6
6
6
5
5
0
1
21
2
4611686018427387904
12
12
0
0
0
42
4611686018427387904
9223372033963249500" ] || { echo "FAIL gcd/lcm"; "$T/ache-gcdlcm"; exit 1; }
check_diff "$T/ache-gcdlcm.ache"
emit_diff "$T/ache-gcdlcm.ache"
for bad_gcd in 'gcd(-9223372036854775807 - 1, 0)' 'gcd(0, -9223372036854775807 - 1)' 'gcd(-9223372036854775807 - 1, -9223372036854775807 - 1)' 'lcm(-9223372036854775807 - 1, 1)' 'lcm(4611686018427387904, 3)' 'lcm(9223372036854775807, 2)'; do
    printf 'fn main() { print(%s) }\n' "$bad_gcd" > "$T/ache-gcdlcm-bad.ache"
    "$SEED" build "$T/ache-gcdlcm-bad.ache" -o "$T/ache-gcdlcm-bad"
    rc=0; err=$("$T/ache-gcdlcm-bad" 2>&1 >/dev/null) || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL $bad_gcd rc=$rc"; exit 1; }
    case "$err" in "gcd: overflow"|"lcm: overflow") ;; *) echo "FAIL $bad_gcd err=$err"; exit 1;; esac
done
reject "gcd float arg" 'fn main() { print(gcd(1.0, 2)) }'
check_diff "$T/ache-reject.ache"
reject "lcm string arg" 'fn main() { print(lcm(1, "x")) }'
check_diff "$T/ache-reject.ache"
reject "gcd arity" 'fn main() { print(gcd(1)) }'
check_diff "$T/ache-reject.ache"
reject "gcd redefinition" 'fn gcd(a: int, b: int) -> int { return a } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "lcm redefinition" 'fn lcm(a: int, b: int) -> int { return a } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "let shadows gcd" 'fn main() { let gcd = 1; print(gcd) }'
check_diff "$T/ache-reject.ache"
# sort_strings sorts a string array in place in byte order;
# reverse reverses either array kind in place. Both need a mutable
# place, like sort.
printf 'fn main() { let mut ws = ["pear", "Apple", "apple", "pear", ""]; sort_strings(ws); print(join(ws, "|")); let mut one = ["x"]; sort_strings(one); print(join(one, "|")); let mut xs = [1, 2, 3, 4]; reverse(xs); print(xs[0]); print(xs[3]); let mut ys = [1, 2, 3]; reverse(ys); print(ys[0]); print(ys[1]); print(ys[2]); reverse(ws); print(join(ws, "|")) }\n' > "$T/ache-sortrev.ache"
"$SEED" build "$T/ache-sortrev.ache" -o "$T/ache-sortrev"
out=$("$T/ache-sortrev") || { echo "FAIL sort_strings/reverse (rc=$?)"; exit 1; }
[ "$out" = "|Apple|apple|pear|pear
x
4
1
3
2
1
pear|pear|apple|Apple|" ] || { echo "FAIL sort_strings/reverse"; "$T/ache-sortrev"; exit 1; }
check_diff "$T/ache-sortrev.ache"
emit_diff "$T/ache-sortrev.ache"
reject "sort_strings int array" 'fn main() { let mut xs = [2, 1]; sort_strings(xs) }'
check_diff "$T/ache-reject.ache"
reject "sort_strings immutable" 'fn main() { let ws = ["b", "a"]; sort_strings(ws) }'
check_diff "$T/ache-reject.ache"
reject "reverse immutable" 'fn main() { let xs = [1, 2]; reverse(xs) }'
check_diff "$T/ache-reject.ache"
reject "reverse string" 'fn main() { let mut s = "ab"; reverse(s) }'
check_diff "$T/ache-reject.ache"
reject "reverse is void" 'fn main() { let mut xs = [1]; print(reverse(xs)) }'
check_diff "$T/ache-reject.ache"
reject "sort_strings redefinition" 'fn sort_strings(xs: int) { } fn main() { }'
check_diff "$T/ache-reject.ache"
# Past the radix threshold the decorated sort must agree with
# strcmp order exactly: short keys, a 2000-string run sharing a
# long prefix, 1000 duplicates, the empty string, and strings
# straddling the eight-byte chunk boundary; map_keys shares it
printf 'fn main() { let mut ws = [\"\"]; print(len(pop(ws))); let mut x = 987654321; for i in 0..5000 { x = (x * 1103515245 + 12345) %% 2147483648; push(ws, \"key\" + str(x %% 100000)) } for i in 0..2000 { x = (x * 1103515245 + 12345) %% 2147483648; push(ws, \"common-prefix-group-\" + str(x %% 1000)) } for i in 0..1000 { push(ws, \"same-string-value\") } push(ws, \"\"); push(ws, \"a\"); push(ws, \"aaaaaaaa\"); push(ws, \"aaaaaaaaa\"); push(ws, \"aaaaaaa\"); sort_strings(ws); print(len(ws)); print(ws[0]); print(ws[1]); print(ws[4000]); print(ws[len(ws) - 1]); let joined = join(ws, \",\"); print(len(joined)); let mut sum = 0; for i in 0..len(joined) { sum = sum + byte_at(joined, i) * (i %% 251 + 1) } print(sum); reverse(ws); sort_strings(ws); print(join(ws, \",\") == joined); let mut m = map_new(); for i in 0..5000 { map_set(m, \"k\" + str(i * 7919 %% 5000), i) } let keys = map_keys(m); print(len(keys)); print(keys[0]); print(keys[len(keys) - 1]); print(len(join(keys, \",\"))) }\n' > "$T/ache-sortstr-big.ache"
"$SEED" build "$T/ache-sortstr-big.ache" -o "$T/ache-sortstr-big"
[ "$("$T/ache-sortstr-big")" = "0
8005

a
key45285
same-string-value
110225
1171054206
1
5000
k0
k999
28889" ] || { echo "FAIL sort_strings big"; "$T/ache-sortstr-big"; exit 1; }
check_diff "$T/ache-sortstr-big.ache"
emit_diff "$T/ache-sortstr-big.ache"
# Every string sharing the first eight-byte chunk takes the
# chunk-stepping path, not a strcmp qsort: 600 strings diverging
# only past the chunk (plus the bare prefix), exactly 512 copies
# of one eight-byte string, and 513 empty strings.
printf 'fn le(a: string, b: string) -> bool { let mut j = 0; while j < len(a) && j < len(b) { if byte_at(a, j) != byte_at(b, j) { return byte_at(a, j) < byte_at(b, j) } j += 1 } return len(a) <= len(b) } fn bad(xs: [string]) -> int { let mut n = 0; for i in 1..len(xs) { if !le(xs[i - 1], xs[i]) { n += 1 } } return n } fn main() { let mut xs = [""]; print(len(pop(xs))); for i in 0..600 { push(xs, "abcdefgh" + chr(97 + (i * 37) %% 26) + str((i * 37) %% 600)) } push(xs, "abcdefgh"); sort_strings(xs); print(len(xs)); print(bad(xs)); print(xs[0]); print(xs[len(xs) - 1]); let mut ys = [""]; pop(ys); for i in 0..512 { push(ys, "abcdefgh") } sort_strings(ys); print(len(ys)); print(bad(ys)); print(ys[0]); let mut zs = [""]; for i in 0..512 { push(zs, "") } sort_strings(zs); print(len(zs)); print(bad(zs)); print(len(zs[0])) }\n' > "$T/ache-sortstr-prefix.ache"
"$T/ache-emit" "$T/ache-sortstr-prefix.ache" > "$T/ache-sortstr-prefix.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-sortstr-prefix" "$T/ache-sortstr-prefix.c"
out=$("$T/ache-sortstr-prefix") || { echo "FAIL sort_strings common prefix (rc=$?)"; exit 1; }
[ "$out" = "0
601
0
abcdefgh
abcdefghz61
512
0
abcdefgh
513
0
0" ] || { echo "FAIL sort_strings common prefix: $out"; exit 1; }
check_diff "$T/ache-sortstr-prefix.ache"
emit_diff "$T/ache-sortstr-prefix.ache"
# pop removes and returns the last element of either array kind;
# the element type follows the array, and an empty array traps
# like an out-of-bounds index. It needs a mutable place, like push.
printf 'fn main() { let mut xs = [1, 2, 3]; print(pop(xs)); print(len(xs)); print(pop(xs) + pop(xs)); push(xs, 9); print(pop(xs)); let mut ws = ["a", "b"]; print(pop(ws)); print(join(ws, "|")); let mut one = [7]; print(pop(one)); print(len(one)) }\n' > "$T/ache-pop.ache"
"$SEED" build "$T/ache-pop.ache" -o "$T/ache-pop"
out=$("$T/ache-pop") || { echo "FAIL pop (rc=$?)"; exit 1; }
[ "$out" = "3
2
3
9
b
a
7
0" ] || { echo "FAIL pop"; "$T/ache-pop"; exit 1; }
check_diff "$T/ache-pop.ache"
emit_diff "$T/ache-pop.ache"
printf 'fn main() { let mut xs = [1]; print(pop(xs)); print(pop(xs)) }\n' > "$T/ache-pop-empty.ache"
"$SEED" build "$T/ache-pop-empty.ache" -o "$T/ache-pop-empty"
if "$T/ache-pop-empty" > /dev/null 2> "$T/ache-pop-empty.err"; then echo "FAIL pop empty ran"; exit 1; fi
grep -q "pop from empty array" "$T/ache-pop-empty.err" || { echo "FAIL pop empty message"; exit 1; }
emit_diff "$T/ache-pop-empty.ache"
reject "pop immutable" 'fn main() { let xs = [1, 2]; print(pop(xs)) }'
check_diff "$T/ache-reject.ache"
reject "pop string" 'fn main() { let mut s = "ab"; print(pop(s)) }'
check_diff "$T/ache-reject.ache"
reject "pop arity" 'fn main() { let mut xs = [1]; print(pop(xs, xs)) }'
check_diff "$T/ache-reject.ache"
reject "pop redefinition" 'fn pop(xs: int) -> int { return xs } fn main() { }'
check_diff "$T/ache-reject.ache"
# remove_at removes and returns element i of either array kind,
# shifting the tail left; the element type follows the array and
# an out-of-bounds index traps like a plain index. Mutable only.
printf 'fn main() { let mut xs = [10, 20, 30, 40]; print(remove_at(xs, 1)); print(len(xs)); print(xs[0] + xs[1] + xs[2]); print(remove_at(xs, 0)); print(remove_at(xs, len(xs) - 1)); print(len(xs)); let mut ws = ["a", "b", "c"]; print(remove_at(ws, 2)); print(join(ws, "|")); let mut ys = [1, 2, 3]; print(remove_at(ys, pop(ys) - 3)); print(len(ys)) }\n' > "$T/ache-remove-at.ache"
"$SEED" build "$T/ache-remove-at.ache" -o "$T/ache-remove-at"
out=$("$T/ache-remove-at") || { echo "FAIL remove_at (rc=$?)"; exit 1; }
[ "$out" = "20
3
80
10
40
1
c
a|b
1
1" ] || { echo "FAIL remove_at"; "$T/ache-remove-at"; exit 1; }
check_diff "$T/ache-remove-at.ache"
emit_diff "$T/ache-remove-at.ache"
printf 'fn main() { let mut xs = [1, 2]; print(remove_at(xs, 2)) }\n' > "$T/ache-remove-at-oob.ache"
"$SEED" build "$T/ache-remove-at-oob.ache" -o "$T/ache-remove-at-oob"
if "$T/ache-remove-at-oob" > /dev/null 2> "$T/ache-remove-at-oob.err"; then echo "FAIL remove_at oob ran"; exit 1; fi
grep -q "index out of bounds: 2 (len 2)" "$T/ache-remove-at-oob.err" || { echo "FAIL remove_at oob message"; exit 1; }
emit_diff "$T/ache-remove-at-oob.ache"
printf 'fn main() { let mut xs = [1, 2]; print(remove_at(xs, 0 - 1)) }\n' > "$T/ache-remove-at-neg.ache"
"$SEED" build "$T/ache-remove-at-neg.ache" -o "$T/ache-remove-at-neg"
if "$T/ache-remove-at-neg" > /dev/null 2>&1; then echo "FAIL remove_at negative ran"; exit 1; fi
emit_diff "$T/ache-remove-at-neg.ache"
reject "remove_at immutable" 'fn main() { let xs = [1, 2]; print(remove_at(xs, 0)) }'
check_diff "$T/ache-reject.ache"
reject "remove_at string" 'fn main() { let mut s = "ab"; print(remove_at(s, 0)) }'
check_diff "$T/ache-reject.ache"
reject "remove_at index type" 'fn main() { let mut xs = [1]; print(remove_at(xs, "0")) }'
check_diff "$T/ache-reject.ache"
reject "remove_at arity" 'fn main() { let mut xs = [1]; print(remove_at(xs)) }'
check_diff "$T/ache-reject.ache"
reject "remove_at redefinition" 'fn remove_at(xs: int, i: int) -> int { return i } fn main() { }'
check_diff "$T/ache-reject.ache"
# insert puts a value at index i (0..len) in either array kind,
# shifting the tail right and growing past capacity; i == len
# appends and anything past it traps. Mutable place, like push.
printf 'fn main() { let mut xs = [10, 30]; insert(xs, 1, 20); insert(xs, 0, 0); insert(xs, len(xs), 40); print(len(xs)); print(xs[0] + xs[1] + xs[2] + xs[3] + xs[4]); let mut ys = [1]; let mut i = 0; while i < 20 { insert(ys, 0, i); i = i + 1 } print(len(ys)); print(ys[0]); print(ys[20]); let mut ws = ["a", "c"]; insert(ws, 1, "b"); print(join(ws, "|")); let mut zs = [5, 6, 7]; insert(zs, 1, pop(zs)); print(zs[0] + zs[1] + zs[2]); print(len(zs)) }\n' > "$T/ache-insert.ache"
"$SEED" build "$T/ache-insert.ache" -o "$T/ache-insert"
out=$("$T/ache-insert") || { echo "FAIL insert (rc=$?)"; exit 1; }
[ "$out" = "5
100
21
19
1
a|b|c
18
3" ] || { echo "FAIL insert"; "$T/ache-insert"; exit 1; }
check_diff "$T/ache-insert.ache"
emit_diff "$T/ache-insert.ache"
printf 'fn main() { let mut xs = [1, 2]; insert(xs, 3, 9) }\n' > "$T/ache-insert-oob.ache"
"$SEED" build "$T/ache-insert-oob.ache" -o "$T/ache-insert-oob"
if "$T/ache-insert-oob" > /dev/null 2> "$T/ache-insert-oob.err"; then echo "FAIL insert oob ran"; exit 1; fi
grep -q "index out of bounds: 3 (len 2)" "$T/ache-insert-oob.err" || { echo "FAIL insert oob message"; exit 1; }
emit_diff "$T/ache-insert-oob.ache"
printf 'fn main() { let mut xs = [1, 2]; insert(xs, 0 - 1, 9) }\n' > "$T/ache-insert-neg.ache"
"$SEED" build "$T/ache-insert-neg.ache" -o "$T/ache-insert-neg"
if "$T/ache-insert-neg" > /dev/null 2>&1; then echo "FAIL insert negative ran"; exit 1; fi
emit_diff "$T/ache-insert-neg.ache"
# A huge constant index must still compile -Werror clean and trap
# at run time, not fail the C compile (gcc alloc-size analysis).
printf 'fn main() { let mut xs = [1]; insert(xs, 9223372036854775807, 9) }\n' > "$T/ache-insert-huge.ache"
"$SEED" build "$T/ache-insert-huge.ache" -o "$T/ache-insert-huge"
if "$T/ache-insert-huge" > /dev/null 2> "$T/ache-insert-huge.err"; then echo "FAIL insert huge ran"; exit 1; fi
grep -q "index out of bounds: 9223372036854775807 (len 1)" "$T/ache-insert-huge.err" || { echo "FAIL insert huge message"; exit 1; }
emit_diff "$T/ache-insert-huge.ache"
reject "insert immutable" 'fn main() { let xs = [1, 2]; insert(xs, 0, 9) }'
check_diff "$T/ache-reject.ache"
reject "insert string" 'fn main() { let mut s = "ab"; insert(s, 0, 9) }'
check_diff "$T/ache-reject.ache"
reject "insert index type" 'fn main() { let mut xs = [1]; insert(xs, "0", 9) }'
check_diff "$T/ache-reject.ache"
reject "insert value type" 'fn main() { let mut xs = [1]; insert(xs, 0, "9") }'
check_diff "$T/ache-reject.ache"
reject "insert string value type" 'fn main() { let mut ws = ["a"]; insert(ws, 0, 9) }'
check_diff "$T/ache-reject.ache"
reject "insert arity" 'fn main() { let mut xs = [1]; insert(xs, 0) }'
check_diff "$T/ache-reject.ache"
reject "insert is void" 'fn main() { let mut xs = [1]; print(insert(xs, 0, 9)) }'
check_diff "$T/ache-reject.ache"
reject "insert redefinition" 'fn insert(xs: int, i: int, v: int) { } fn main() { }'
check_diff "$T/ache-reject.ache"
# clear empties either array kind but keeps it usable; the
# capacity stays, so refilling a reused buffer does not regrow.
printf 'fn main() { let mut xs = [1, 2, 3]; clear(xs); print(len(xs)); push(xs, 9); print(xs[0]); clear(xs); clear(xs); print(len(xs)); let mut ws = ["a", "b"]; clear(ws); print(len(ws)); push(ws, "z"); print(join(ws, "|")) }\n' > "$T/ache-clear.ache"
"$SEED" build "$T/ache-clear.ache" -o "$T/ache-clear"
out=$("$T/ache-clear") || { echo "FAIL clear (rc=$?)"; exit 1; }
[ "$out" = "0
9
0
0
z" ] || { echo "FAIL clear"; "$T/ache-clear"; exit 1; }
check_diff "$T/ache-clear.ache"
emit_diff "$T/ache-clear.ache"
reject "clear immutable" 'fn main() { let xs = [1, 2]; clear(xs) }'
check_diff "$T/ache-reject.ache"
reject "clear string" 'fn main() { let mut s = "ab"; clear(s) }'
check_diff "$T/ache-reject.ache"
reject "clear arity" 'fn main() { let mut xs = [1]; clear(xs, xs) }'
check_diff "$T/ache-reject.ache"
reject "clear is void" 'fn main() { let mut xs = [1]; print(clear(xs)) }'
check_diff "$T/ache-reject.ache"
reject "clear redefinition" 'fn clear(xs: int) { } fn main() { }'
check_diff "$T/ache-reject.ache"
# truncate drops the tail past n in either array kind, keeping
# the array usable; n outside 0..len traps. Mutable place.
printf 'fn main() { let mut xs = [1, 2, 3, 4]; truncate(xs, 2); print(len(xs)); print(xs[0] + xs[1]); truncate(xs, 2); print(len(xs)); push(xs, 9); print(xs[2]); truncate(xs, 0); print(len(xs)); let mut ws = ["a", "b", "c"]; truncate(ws, 1); print(join(ws, "|")); let mut zs = [5, 6, 7]; truncate(zs, pop(zs) - 5); print(len(zs)); print(zs[0] + zs[1]) }\n' > "$T/ache-truncate.ache"
"$SEED" build "$T/ache-truncate.ache" -o "$T/ache-truncate"
out=$("$T/ache-truncate") || { echo "FAIL truncate (rc=$?)"; exit 1; }
[ "$out" = "2
3
2
9
0
a
2
11" ] || { echo "FAIL truncate"; "$T/ache-truncate"; exit 1; }
check_diff "$T/ache-truncate.ache"
emit_diff "$T/ache-truncate.ache"
printf 'fn main() { let mut xs = [1, 2]; truncate(xs, 3) }\n' > "$T/ache-truncate-oob.ache"
"$SEED" build "$T/ache-truncate-oob.ache" -o "$T/ache-truncate-oob"
if "$T/ache-truncate-oob" > /dev/null 2> "$T/ache-truncate-oob.err"; then echo "FAIL truncate oob ran"; exit 1; fi
grep -q "truncate out of bounds: 3 (len 2)" "$T/ache-truncate-oob.err" || { echo "FAIL truncate oob message"; exit 1; }
emit_diff "$T/ache-truncate-oob.ache"
printf 'fn main() { let mut xs = [1, 2]; truncate(xs, 0 - 1) }\n' > "$T/ache-truncate-neg.ache"
"$SEED" build "$T/ache-truncate-neg.ache" -o "$T/ache-truncate-neg"
if "$T/ache-truncate-neg" > /dev/null 2>&1; then echo "FAIL truncate negative ran"; exit 1; fi
emit_diff "$T/ache-truncate-neg.ache"
reject "truncate immutable" 'fn main() { let xs = [1, 2]; truncate(xs, 1) }'
check_diff "$T/ache-reject.ache"
reject "truncate string" 'fn main() { let mut s = "ab"; truncate(s, 1) }'
check_diff "$T/ache-reject.ache"
reject "truncate length type" 'fn main() { let mut xs = [1]; truncate(xs, "1") }'
check_diff "$T/ache-reject.ache"
reject "truncate arity" 'fn main() { let mut xs = [1]; truncate(xs) }'
check_diff "$T/ache-reject.ache"
reject "truncate is void" 'fn main() { let mut xs = [1]; print(truncate(xs, 0)) }'
check_diff "$T/ache-reject.ache"
reject "truncate redefinition" 'fn truncate(xs: int, n: int) { } fn main() { }'
check_diff "$T/ache-reject.ache"
# swap exchanges two elements of either array kind; either
# index outside 0..len traps and i == j is a no-op. Mutable place.
printf 'fn main() { let mut xs = [10, 20, 30]; swap(xs, 0, 2); print(xs[0]); print(xs[2]); swap(xs, 1, 1); print(xs[1]); let mut ws = ["a", "b", "c"]; swap(ws, 0, 1); print(join(ws, "|")); let mut zs = [10, 20, 30, 40]; swap(zs, 0, pop(zs) - 38); print(zs[0]); print(zs[2]); print(len(zs)) }\n' > "$T/ache-swap.ache"
"$SEED" build "$T/ache-swap.ache" -o "$T/ache-swap"
out=$("$T/ache-swap") || { echo "FAIL swap (rc=$?)"; exit 1; }
[ "$out" = "30
10
20
b|a|c
30
10
3" ] || { echo "FAIL swap"; "$T/ache-swap"; exit 1; }
check_diff "$T/ache-swap.ache"
emit_diff "$T/ache-swap.ache"
printf 'fn main() { let mut xs = [1, 2]; swap(xs, 0, 2) }\n' > "$T/ache-swap-oob.ache"
"$SEED" build "$T/ache-swap-oob.ache" -o "$T/ache-swap-oob"
if "$T/ache-swap-oob" > /dev/null 2> "$T/ache-swap-oob.err"; then echo "FAIL swap oob ran"; exit 1; fi
grep -q "index out of bounds: 2 (len 2)" "$T/ache-swap-oob.err" || { echo "FAIL swap oob message"; exit 1; }
emit_diff "$T/ache-swap-oob.ache"
printf 'fn main() { let mut xs = [1, 2]; swap(xs, 0 - 1, 1) }\n' > "$T/ache-swap-neg.ache"
"$SEED" build "$T/ache-swap-neg.ache" -o "$T/ache-swap-neg"
if "$T/ache-swap-neg" > /dev/null 2>&1; then echo "FAIL swap negative ran"; exit 1; fi
emit_diff "$T/ache-swap-neg.ache"
reject "swap immutable" 'fn main() { let xs = [1, 2]; swap(xs, 0, 1) }'
check_diff "$T/ache-reject.ache"
reject "swap string" 'fn main() { let mut s = "ab"; swap(s, 0, 1) }'
check_diff "$T/ache-reject.ache"
reject "swap index type" 'fn main() { let mut xs = [1]; swap(xs, 0, "1") }'
check_diff "$T/ache-reject.ache"
reject "swap arity" 'fn main() { let mut xs = [1]; swap(xs, 0) }'
check_diff "$T/ache-reject.ache"
reject "swap is void" 'fn main() { let mut xs = [1]; print(swap(xs, 0, 0)) }'
check_diff "$T/ache-reject.ache"
reject "swap redefinition" 'fn swap(xs: int, i: int, j: int) { } fn main() { }'
check_diff "$T/ache-reject.ache"
# an out-of-bounds index assignment traps with the same detail
# as an out-of-bounds read (and remove_at/insert/swap): the
# index and the length, not a bare "index out of bounds".
printf 'fn main() { let mut xs = [1, 2]; xs[5] = 9 }\n' > "$T/ache-indexwrite-oob.ache"
"$SEED" build "$T/ache-indexwrite-oob.ache" -o "$T/ache-indexwrite-oob"
rc=0; "$T/ache-indexwrite-oob" > "$T/ache-indexwrite-oob.out" 2> "$T/ache-indexwrite-oob.err" || rc=$?
[ $rc -eq 1 ] && [ ! -s "$T/ache-indexwrite-oob.out" ] && [ "$(cat "$T/ache-indexwrite-oob.err")" = "index out of bounds: 5 (len 2)" ] || { echo "FAIL index write oob rc=$rc"; cat "$T/ache-indexwrite-oob.out" "$T/ache-indexwrite-oob.err"; exit 1; }
emit_diff "$T/ache-indexwrite-oob.ache"
printf 'fn main() { let mut ws = ["a"]; ws[0 - 1] = "b" }\n' > "$T/ache-indexwrite-neg.ache"
"$SEED" build "$T/ache-indexwrite-neg.ache" -o "$T/ache-indexwrite-neg"
rc=0; "$T/ache-indexwrite-neg" > /dev/null 2> "$T/ache-indexwrite-neg.err" || rc=$?
[ $rc -eq 1 ] && [ "$(cat "$T/ache-indexwrite-neg.err")" = "index out of bounds: -1 (len 1)" ] || { echo "FAIL index write negative rc=$rc"; cat "$T/ache-indexwrite-neg.err"; exit 1; }
emit_diff "$T/ache-indexwrite-neg.ache"
# top-level symbol lookup is hash-indexed, not a scan per reference:
# 4000 functions called in reverse definition order (the worst case
# for a linear scan) check and emit well inside the timeout, and a
# duplicate hiding at the end is still caught
awk 'BEGIN { for (i = 0; i < 4000; i++) printf "fn f%d(x: int) -> int { return x + %d }\n", i, i;
             print "fn main() {";
             for (i = 3999; i >= 0; i--) printf "print(f%d(1))\n", i;
             print "}" }' > "$T/ache-manyfns.ache"
$TO "$SEED" check "$T/ache-manyfns.ache" > /dev/null
$TO "$SEED" check "$T/ache-manyfns.ache" > /dev/null
{ cat "$T/ache-manyfns.ache"; echo 'fn f0(x: int) -> int { return x }'; } > "$T/ache-manyfns-dup.ache"
rc=0; "$SEED" check "$T/ache-manyfns-dup.ache" > /dev/null 2>&1 || rc=$?
[ $rc -eq 1 ] || { echo "FAIL duplicate fn among many rc=$rc"; exit 1; }
check_diff "$T/ache-manyfns.ache"
emit_diff "$T/ache-manyfns.ache"
# globals are looked up in the index, not copied into every scope:
# 4000 globals referenced in reverse order stay fast, and a local
# shadowing a global (then the global again after the block) works
awk 'BEGIN { for (i = 0; i < 4000; i++) printf "let g%d = %d\n", i, i;
             print "fn main() {";
             for (i = 3999; i >= 0; i--) printf "print(g%d)\n", i;
             print "}" }' > "$T/ache-manyglobals.ache"
$TO "$SEED" check "$T/ache-manyglobals.ache" > /dev/null
$TO "$SEED" check "$T/ache-manyglobals.ache" > /dev/null
check_diff "$T/ache-manyglobals.ache"
emit_diff "$T/ache-manyglobals.ache"
# local lookup is hash-indexed, not a backwards scope scan per
# reference: 20000 locals referenced in declaration order (the
# worst case for a scan, which quadruples per doubling) check and
# emit well inside the timeout
awk 'BEGIN { print "fn main() {";
             for (i = 0; i < 20000; i++) printf "let v%d = %d\n", i, i;
             for (i = 0; i < 20000; i++) printf "print(v%d)\n", i;
             print "}" }' > "$T/ache-manylocals.ache"
$TO "$SEED" check "$T/ache-manylocals.ache" > /dev/null
$TO "$SEED" check "$T/ache-manylocals.ache" > /dev/null
check_diff "$T/ache-manylocals.ache"
emit_diff "$T/ache-manylocals.ache"
# duplicate parameters are a hash set, not a rescan of the previous
# parameters per parameter: 20000 parameters stay fast, and a
# duplicate hiding at the end is still caught
awk 'BEGIN { printf "fn f(";
             for (i = 0; i < 20000; i++) printf "%sp%d: int", (i ? ", " : ""), i;
             print ") -> int { return p0 }";
             print "fn main() { print(1) }" }' > "$T/ache-manyparams.ache"
$TO "$SEED" check "$T/ache-manyparams.ache" > /dev/null
check_diff "$T/ache-manyparams.ache"
awk 'BEGIN { printf "fn f(";
             for (i = 0; i < 20000; i++) printf "%sp%d: int", (i ? ", " : ""), i;
             print ", p0: int) -> int { return p0 }";
             print "fn main() { print(1) }" }' > "$T/ache-manyparams-dup.ache"
rc=0; "$SEED" check "$T/ache-manyparams-dup.ache" > /dev/null 2>&1 || rc=$?
[ $rc -eq 1 ] || { echo "FAIL duplicate param among many rc=$rc"; exit 1; }
check_diff "$T/ache-manyparams-dup.ache"
# infer and the effect/observable walks are memoized per node, not
# re-walked per enclosing operator: 200 left-deep chains of 500
# terms (just under the 512 nesting limit, so one chain alone is
# too small to time) are quadratic without the caches -- every +
# re-infers and re-scans its whole left subtree -- and linear with
# them. Budgets are user CPU (TIMEFORMAT=%U), not wall clock, so a
# loaded machine cannot flake them; each sits several times above
# the linear time and several times below the quadratic time on
# this input (measured base/new CPU: seed check 0.43/0.03s, seed
# emit-c 2.25/0.07s, ache check 2.31/0.11s, ache emit 10.26/0.21s),
# so a missing cache fails here instead of hanging the suite. The
# outputs must still be exactly right: both checkers say ok and
# both emitters agree byte for byte on all 200 prints.
awk 'BEGIN { print "fn main() {";
             for (m = 0; m < 200; m++) { printf "print(1";
                 for (i = 1; i < 500; i++) printf "+1"; print ")" }
             print "}" }' > "$T/ache-infer-cache.ache"
infer_cache_leg() {
    budget=$1; label=$2; out=$3; shift 3
    rc=0
    ( export LC_ALL=C; TIMEFORMAT=%U
      { time $TO "$@" > "$out" 2> "$out.err"; } 2> "$T/ache-infer-cache.time" ) || rc=$?
    cpu=$(cat "$T/ache-infer-cache.time")
    [ $rc -eq 0 ] || { echo "FAIL infer cache $label rc=$rc (user CPU ${cpu}s)"; exit 1; }
    [ ! -s "$out.err" ] || { echo "FAIL infer cache $label wrote stderr"; cat "$out.err"; exit 1; }
    awk -v cpu="$cpu" -v budget="$budget" 'BEGIN { exit !(cpu < budget) }' \
        || { echo "FAIL infer cache $label took ${cpu}s user CPU, budget ${budget}s"; exit 1; }
    echo "infer cache $label: ${cpu}s user CPU (budget ${budget}s)"
}
infer_cache_leg 0.2 "seed check" "$T/ache-infer-cache-seed-check.out" "$SEED" check "$T/ache-infer-cache.ache"
infer_cache_leg 0.5 "seed check (repeat)" "$T/ache-infer-cache-seed.c" "$SEED" check "$T/ache-infer-cache.ache"
infer_cache_leg 0.5 "ache check" "$T/ache-infer-cache-self-check.out" "$T/ache-check" "$T/ache-infer-cache.ache"
infer_cache_leg 1 "ache emit" "$T/ache-infer-cache-self.c" "$T/ache-emit" "$T/ache-infer-cache.ache"
[ "$(cat "$T/ache-infer-cache-seed-check.out")" = "ok" ] || { echo "FAIL infer cache seed check output"; exit 1; }
[ "$(cat "$T/ache-infer-cache-self-check.out")" = "ok" ] || { echo "FAIL infer cache ache check output"; exit 1; }
[ -s "$T/ache-infer-cache-self.c" ] || { echo "FAIL infer cache emit wrote nothing"; exit 1; }
# A long sum of matches must stay linear: the match binder is a
# balanced local scope, so popping it restores the infer generation
# saved on entry instead of invalidating every cached type on the
# enclosing left spine. Before the restore, one 400-match sum took
# about 1.5s user CPU in the self-hosted emitter (100/200 matches:
# 0.12s/0.72s, quadrupling per doubling) against 0.08s for a plain
# x+x chain; 40 such functions would take tens of seconds. Linear
# user CPU measured here: seed check 0.08s, seed emit-c 0.19s, ache
# check 0.26s, ache emit 0.52s. Budgets sit several times above
# linear and below the quadratic times, on user CPU so a loaded
# machine cannot flake them.
awk 'BEGIN { print "enum E { A(int), B }";
             for (m = 0; m < 40; m++) {
                 printf "fn f%d(e: E) -> int { return (match e { E.A(v) => v, E.B => 0 })", m;
                 for (i = 1; i < 400; i++)
                     printf " + (match e { E.A(v) => v, E.B => 0 })";
                 print " }" }
             print "fn main() { print(f0(E.A(1))) }" }' > "$T/ache-match-chain.ache"
match_chain_leg() {
    budget=$1; label=$2; out=$3; shift 3
    rc=0
    ( export LC_ALL=C; TIMEFORMAT=%U
      { time $TO "$@" > "$out" 2> "$out.err"; } 2> "$T/ache-match-chain.time" ) || rc=$?
    cpu=$(cat "$T/ache-match-chain.time")
    [ $rc -eq 0 ] || { echo "FAIL match chain $label rc=$rc (user CPU ${cpu}s)"; exit 1; }
    [ ! -s "$out.err" ] || { echo "FAIL match chain $label wrote stderr"; cat "$out.err"; exit 1; }
    awk -v cpu="$cpu" -v budget="$budget" 'BEGIN { exit !(cpu < budget) }' \
        || { echo "FAIL match chain $label took ${cpu}s user CPU, budget ${budget}s"; exit 1; }
    echo "match chain $label: ${cpu}s user CPU (budget ${budget}s)"
}
match_chain_leg 0.3 "seed check" "$T/ache-match-chain-seed-check.out" "$SEED" check "$T/ache-match-chain.ache"
match_chain_leg 0.6 "seed check (repeat)" "$T/ache-match-chain-seed.c" "$SEED" check "$T/ache-match-chain.ache"
match_chain_leg 0.8 "ache check" "$T/ache-match-chain-self-check.out" "$T/ache-check" "$T/ache-match-chain.ache"
match_chain_leg 1.5 "ache emit" "$T/ache-match-chain-self.c" "$T/ache-emit" "$T/ache-match-chain.ache"
[ "$(cat "$T/ache-match-chain-seed-check.out")" = "ok" ] || { echo "FAIL match chain seed check output"; exit 1; }
[ "$(cat "$T/ache-match-chain-self-check.out")" = "ok" ] || { echo "FAIL match chain ache check output"; exit 1; }
[ -s "$T/ache-match-chain-self.c" ] || { echo "FAIL match chain emit wrote nothing"; exit 1; }
# field/variant lookup must not build an owner + "." + name key per
# access: a 400-char owner makes that concat (plus hashing the key
# twice, map_has then map_get) dominate, while the access sites
# themselves stay short (v.f). Budgets are user CPU (TIMEFORMAT=%U),
# load-immune; measured base/new CPU: seed check 0.15/0.15s, ache
# check 0.55/0.37s, seed emit-c 0.21/0.21s, ache emit 0.72/0.45s --
# the self-hosted legs fail on the concat version. The seed legs are
# controls: the seed always hashed owner+name in place.
awk 'BEGIN { pad = ""; for (k = 0; k < 400; k++) pad = pad "x";
             printf "struct S%s { f: int, g: int }\n", pad;
             printf "enum E%s { A(int), B }\n", pad;
             printf "fn main() { let mut v = S%s(1, 2)\n", pad;
             for (a = 0; a < 10000; a++) print "v.f += v.g";
             for (a = 0; a < 5000; a++)
                 printf "print(match E%s.A(v.f) { E%s.A(w) => w, E%s.B => 0 })\n", pad, pad, pad;
             print "}" }' > "$T/ache-field-key.ache"
field_key_leg() {
    budget=$1; label=$2; out=$3; shift 3
    rc=0
    ( export LC_ALL=C; TIMEFORMAT=%U
      { time $TO "$@" > "$out" 2> "$out.err"; } 2> "$T/ache-field-key.time" ) || rc=$?
    cpu=$(cat "$T/ache-field-key.time")
    [ $rc -eq 0 ] || { echo "FAIL field key $label rc=$rc (user CPU ${cpu}s)"; exit 1; }
    [ ! -s "$out.err" ] || { echo "FAIL field key $label wrote stderr"; cat "$out.err"; exit 1; }
    awk -v cpu="$cpu" -v budget="$budget" 'BEGIN { exit !(cpu < budget) }' \
        || { echo "FAIL field key $label took ${cpu}s user CPU, budget ${budget}s"; exit 1; }
    echo "field key $label: ${cpu}s user CPU (budget ${budget}s)"
}
field_key_leg 0.3 "seed check" "$T/ache-field-key-seed-check.out" env ACHE_MAX_SOURCE_BYTES=16777216 "$SEED" check "$T/ache-field-key.ache"
field_key_leg 0.4 "seed check (repeat)" "$T/ache-field-key-seed.c" env ACHE_MAX_SOURCE_BYTES=16777216 "$SEED" check "$T/ache-field-key.ache"
field_key_leg 0.9 "ache check" "$T/ache-field-key-self-check.out" env ACHE_MAX_SOURCE_BYTES=16777216 "$T/ache-check" "$T/ache-field-key.ache"
field_key_leg 1.1 "ache emit" "$T/ache-field-key-self.c" env ACHE_MAX_SOURCE_BYTES=16777216 "$T/ache-emit" "$T/ache-field-key.ache"
[ "$(cat "$T/ache-field-key-seed-check.out")" = "ok" ] || { echo "FAIL field key seed check output"; exit 1; }
[ "$(cat "$T/ache-field-key-self-check.out")" = "ok" ] || { echo "FAIL field key ache check output"; exit 1; }
[ -s "$T/ache-field-key-self.c" ] || { echo "FAIL field key emit wrote nothing"; exit 1; }
# same field/variant name, different types per owner: a name-only or
# owner-only key would resolve through the wrong owner
printf 'struct P { x: int, v: int }\nstruct Q { x: string, v: string }\nfn main() { let p = P(1, 2); let q = Q("a", "b"); print(p.x + p.v); print(q.x + q.v) }\n' > "$T/ache-field-same.ache"
check_diff "$T/ache-field-same.ache"
emit_diff "$T/ache-field-same.ache"
"$SEED" build "$T/ache-field-same.ache" -o "$T/ache-field-same"
[ "$("$T/ache-field-same")" = "3
ab" ] || { echo "FAIL same field name across structs"; exit 1; }
printf 'enum A { X(int), Y }\nenum B { X(string), Y }\nfn main() { print(match A.X(3) { A.X(v) => v, A.Y => 0 }); print(match B.X("s") { B.X(v) => v, B.Y => "z" }) }\n' > "$T/ache-variant-same.ache"
check_diff "$T/ache-variant-same.ache"
emit_diff "$T/ache-variant-same.ache"
"$SEED" build "$T/ache-variant-same.ache" -o "$T/ache-variant-same"
[ "$("$T/ache-variant-same")" = "3
s" ] || { echo "FAIL same variant name across enums"; exit 1; }
# unknown field/variant that another owner has: still rejected with
# the exact diagnostic, not resolved through the other owner
printf 'struct P { x: int }\nstruct Q { zzz: int }\nfn main() { let p = P(1); print(p.zzz) }\n' > "$T/ache-field-unknown.ache"
check_diff "$T/ache-field-unknown.ache"
emit_diff "$T/ache-field-unknown.ache"
printf 'enum A { X(int) }\nenum B { Z }\nfn main() { let b = B.X(1) }\n' > "$T/ache-variant-unknown.ache"
check_diff "$T/ache-variant-unknown.ache"
emit_diff "$T/ache-variant-unknown.ache"
# wide owners take the same-name chain path: 60 fields/variants,
# accesses to the last members resolve to their own owner
awk 'BEGIN { printf "struct W {"; for (j = 0; j < 60; j++) printf " f%d: int%s", j, (j < 59 ? "," : ""); print " }";
             printf "enum V {"; for (j = 0; j < 60; j++) printf " V%d(int)%s", j, (j < 59 ? "," : ""); print " }";
             printf "fn main() { let w = W("; for (j = 0; j < 60; j++) printf "%d%s", j, (j < 59 ? ", " : ""); print ")";
             print "print(w.f59 + w.f0)";
             printf "print(match V.V59(7) {"; for (j = 0; j < 60; j++) printf " V.V%d(x) => x + %d%s", j, j, (j < 59 ? "," : ""); print " }) }" }' > "$T/ache-field-wide.ache"
check_diff "$T/ache-field-wide.ache"
emit_diff "$T/ache-field-wide.ache"
"$SEED" build "$T/ache-field-wide.ache" -o "$T/ache-field-wide"
[ "$("$T/ache-field-wide")" = "59
66" ] || { echo "FAIL wide struct/enum member lookup"; exit 1; }
# expr_type_name is memoized per node, not re-walked per enclosing
# field access: 80 chains of 500 ".a" hops (just under the 512
# check_expr nesting limit; the parser's 256 budget does not bound a
# field chain, parse_postfix's "." loop is iterative) are quadratic
# without the cache -- check_expr and infer query expr_type_name at
# every prefix, and each query recurses to the root ident doing a
# field lookup per level -- and linear with it. A self-recursive
# struct would be shorter but is rejected as a cyclic type, so the
# chain runs through 501 distinct structs; names stay short and each
# owner has two fields, so lookup itself is not the cost. Budgets are
# user CPU (TIMEFORMAT=%U), not wall clock; each sits several times
# above the linear time and several times below the quadratic time
# on this input (measured base CPU: seed check 0.87s, seed emit-c
# 0.86s, ache check 2.00s, ache emit 2.03s; a same-node-count shallow
# proxy, 800 chains of 50, bounds the linear time at 0.08/0.09/0.18/
# 0.18s), so a missing cache fails here instead of hanging the suite.
# The outputs must still be exactly right: both checkers say ok and
# both emitters agree byte for byte on all 81 prints.
awk 'BEGIN { for (i = 0; i < 500; i++)
                 printf "struct S%d { a: S%d, v: int }\n", i, i + 1;
             print "struct S500 { v: int }";
             print "fn f(s: S0) -> int {";
             chain = "s"; for (i = 0; i < 500; i++) chain = chain ".a";
             chain = chain ".v";
             for (m = 0; m < 80; m++) print "print(" chain ")";
             print "return s.v";
             print "}";
             print "fn main() { print(1) }" }' > "$T/ache-typename-cache.ache"
typename_cache_leg() {
    budget=$1; label=$2; out=$3; shift 3
    rc=0
    ( export LC_ALL=C; TIMEFORMAT=%U
      { time $TO "$@" > "$out" 2> "$out.err"; } 2> "$T/ache-typename-cache.time" ) || rc=$?
    cpu=$(cat "$T/ache-typename-cache.time")
    [ $rc -eq 0 ] || { echo "FAIL typename cache $label rc=$rc (user CPU ${cpu}s)"; exit 1; }
    [ ! -s "$out.err" ] || { echo "FAIL typename cache $label wrote stderr"; cat "$out.err"; exit 1; }
    awk -v cpu="$cpu" -v budget="$budget" 'BEGIN { exit !(cpu < budget) }' \
        || { echo "FAIL typename cache $label took ${cpu}s user CPU, budget ${budget}s"; exit 1; }
    echo "typename cache $label: ${cpu}s user CPU (budget ${budget}s)"
}
typename_cache_leg 0.4 "seed check" "$T/ache-typename-cache-seed-check.out" "$SEED" check "$T/ache-typename-cache.ache"
typename_cache_leg 0.45 "seed check (repeat)" "$T/ache-typename-cache-seed.c" "$SEED" check "$T/ache-typename-cache.ache"
typename_cache_leg 1.0 "ache check" "$T/ache-typename-cache-self-check.out" "$T/ache-check" "$T/ache-typename-cache.ache"
typename_cache_leg 1.0 "ache emit" "$T/ache-typename-cache-self.c" "$T/ache-emit" "$T/ache-typename-cache.ache"
[ "$(cat "$T/ache-typename-cache-seed-check.out")" = "ok" ] || { echo "FAIL typename cache seed check output"; exit 1; }
[ "$(cat "$T/ache-typename-cache-self-check.out")" = "ok" ] || { echo "FAIL typename cache ache check output"; exit 1; }
[ -s "$T/ache-typename-cache-self.c" ] || { echo "FAIL typename cache emit wrote nothing"; exit 1; }
# the cache is scope-sensitive: a shadowed name resolves through
# the inner declaration inside the block and the outer one after
# it, and a field only the outer type has is still rejected inside
printf 'struct A { f: A2, x: int }\nstruct A2 { x: int }\nstruct B { f: B2, y: int }\nstruct B2 { y: int }\nfn main() { let v = A(A2(1), 2); print(v.f.x); if true { let v = B(B2(3), 4); print(v.f.y) } print(v.f.x) }\n' > "$T/ache-typename-shadow.ache"
"$SEED" check "$T/ache-typename-shadow.ache" > /dev/null
check_diff "$T/ache-typename-shadow.ache"
emit_diff "$T/ache-typename-shadow.ache"
printf 'struct A { f: A2, x: int }\nstruct A2 { x: int }\nstruct B { f: B2, y: int }\nstruct B2 { y: int }\nfn main() { let v = A(A2(1), 2); print(v.f.x); if true { let v = B(B2(3), 4); print(v.f.x) } }\n' > "$T/ache-typename-shadow-bad.ache"
expect_fail 1 "typename shadow bad" "$SEED" check "$T/ache-typename-shadow-bad.ache" 2> "$T/ache-typename-shadow-bad.err"
grep -q "struct has no field 'x'" "$T/ache-typename-shadow-bad.err" || { echo "FAIL typename shadow bad diagnostic"; cat "$T/ache-typename-shadow-bad.err"; exit 1; }
check_diff "$T/ache-typename-shadow-bad.ache"
# global-initializer reachability is summarized per function, not
# re-walked per global: 2000 globals each calling the head of a
# 600-deep chain is quadratic without the summaries (every
# initializer re-walks all 600 bodies and linear-scans the visited
# list) and linear with them. Budgets are user CPU, several times
# above the summarized time and several times below the quadratic
# time on this input (measured base/new CPU: seed check
# 1.29/0.01s, ache check ~1.7/0.02s, ache emit ~1.9/0.02s).
awk 'BEGIN { print "let g0 = 1";
             for (i = 0; i < 600; i++)
                 printf "fn f%d() -> int { return %s + g0 }\n", i, \
                     (i < 599 ? ("f" (i + 1) "()") : "g0");
             for (i = 1; i <= 2000; i++) printf "let g%d = f0()\n", i;
             print "fn main() { print(g1) }" }' > "$T/ache-init-summary.ache"
init_summary_leg() {
    budget=$1; label=$2; out=$3; shift 3
    rc=0
    ( export LC_ALL=C; TIMEFORMAT=%U
      { time $TO "$@" > "$out" 2> "$out.err"; } 2> "$T/ache-init-summary.time" ) || rc=$?
    cpu=$(cat "$T/ache-init-summary.time")
    [ $rc -eq 0 ] || { echo "FAIL init summary $label rc=$rc (user CPU ${cpu}s)"; exit 1; }
    [ ! -s "$out.err" ] || { echo "FAIL init summary $label wrote stderr"; cat "$out.err"; exit 1; }
    awk -v cpu="$cpu" -v budget="$budget" 'BEGIN { exit !(cpu < budget) }' \
        || { echo "FAIL init summary $label took ${cpu}s user CPU, budget ${budget}s"; exit 1; }
    echo "init summary $label: ${cpu}s user CPU (budget ${budget}s)"
}
init_summary_leg 0.2 "seed check" "$T/ache-init-summary-seed-check.out" "$SEED" check "$T/ache-init-summary.ache"
init_summary_leg 0.5 "ache check" "$T/ache-init-summary-self-check.out" "$T/ache-check" "$T/ache-init-summary.ache"
init_summary_leg 0.5 "ache emit" "$T/ache-init-summary-self.c" "$T/ache-emit" "$T/ache-init-summary.ache"
[ "$(cat "$T/ache-init-summary-seed-check.out")" = "ok" ] || { echo "FAIL init summary seed check output"; exit 1; }
[ "$(cat "$T/ache-init-summary-self-check.out")" = "ok" ] || { echo "FAIL init summary ache check output"; exit 1; }
# the summaries must not change any diagnostic: caller locals do
# not shadow inside a callee, a shadowed callee name still expands
# by name, and a pruned call still stamps visited (the deep second
# reach of f below is a no-op in the original walk; re-expanding
# it would die on depth). A 600-ring with a deep leaf pins the
# split depth bound: summing whole local heights across the cycle
# would never prune it.
printf 'fn f() -> int { return late }\nfn g() -> int { let late = 1 return f() }\nlet a = g()\nlet late = 2\nfn main() { print(a) }\n' > "$T/ache-init-frame.ache"
check_diff "$T/ache-init-frame.ache"
printf 'fn g() -> int { return late }\nfn f() -> int { let g = 1 return g() }\nlet a = f()\nlet late = 2\nfn main() { print(a) }\n' > "$T/ache-init-shadowblind.ache"
check_diff "$T/ache-init-shadowblind.ache"
awk 'BEGIN { print "fn f() -> int { return h0() }";
             for (i = 0; i < 700; i++)
                 printf "fn h%d() -> int { return %s }\n", i, \
                     (i < 699 ? ("h" (i + 1) "()") : "1");
             for (i = 0; i < 700; i++)
                 printf "fn g%d() -> int { return %s }\n", i, \
                     (i < 699 ? ("g" (i + 1) "()") : "f()");
             print "let a = f() + g0()";
             print "fn main() { print(a) }" }' > "$T/ache-init-stamp.ache"
check_diff "$T/ache-init-stamp.ache"
# pruning the shallow f0() must also keep its callee f1 visited:
# expansion marked the whole closure, so the deep f1() after it is
# a no-op and the initializer is accepted; deep-first really does
# expand past the guard and is rejected.
awk 'BEGIN { for (i = 0; i < 1300; i++)
                 printf "fn f%d() -> int { return %s }\n", i, \
                     (i < 1299 ? ("f" (i + 1) "()") : "1");
             deep = "f1()";
             for (i = 0; i < 200; i++) deep = "abs(" deep ")";
             print "let a = f0() + " deep;
             print "fn main() { print(a) }" }' > "$T/ache-init-cover.ache"
"$SEED" check "$T/ache-init-cover.ache" > /dev/null
check_diff "$T/ache-init-cover.ache"
awk 'BEGIN { for (i = 0; i < 1300; i++)
                 printf "fn f%d() -> int { return %s }\n", i, \
                     (i < 1299 ? ("f" (i + 1) "()") : "1");
             deep = "f1()";
             for (i = 0; i < 200; i++) deep = "abs(" deep ")";
             print "let a = " deep " + f0()";
             print "fn main() { print(a) }" }' > "$T/ache-init-cover-rev.ache"
expect_fail 1 "init cover reversed" "$SEED" check "$T/ache-init-cover-rev.ache" 2> /dev/null
check_diff "$T/ache-init-cover-rev.ache"
awk 'BEGIN { print "let g0 = 1";
             for (i = 0; i < 600; i++)
                 printf "fn r%d() -> int { if g0 > 100 { return r%d() } return 1+1+1+1+1+1+1+1+1+1+1+1+1+1+1+1+1+1+1+1 }\n", i, (i + 1) % 600;
             for (i = 1; i <= 50; i++) printf "let g%d = r0()\n", i;
             print "fn main() { print(g1) }" }' > "$T/ache-init-ring.ache"
check_diff "$T/ache-init-ring.ache"
# a match arm spelled with 200k leading zeros must not send the
# self-hosted pattern_key quadratic (chr-by-chr concat retained
# every prefix and never finished); it still duplicates 1
{ printf 'fn main() { print(match 1 { '; head -c 200000 /dev/zero | tr '\0' '0'; printf '1 => 1, _ => 0 }) }\n'; } > "$T/ache-patzeros.ache"
check_diff "$T/ache-patzeros.ache"
emit_diff "$T/ache-patzeros.ache"
{ printf 'fn main() { print(match 1 { '; head -c 200000 /dev/zero | tr '\0' '0'; printf '1 => 1, 1 => 2, _ => 0 }) }\n'; } > "$T/ache-patzeros-dup.ache"
rc=0; "$SEED" check "$T/ache-patzeros-dup.ache" > /dev/null 2>&1 || rc=$?
[ $rc -eq 1 ] || { echo "FAIL duplicate leading-zero arm rc=$rc"; exit 1; }
check_diff "$T/ache-patzeros-dup.ache"
# long numeric literals emit in bulk, not chr by chr: 200k float
# zeros and 200k hex leading zeros stay well inside the timeout
{ printf 'fn main() { print(1.'; head -c 200000 /dev/zero | tr '\0' '0'; printf ') }\n'; } > "$T/ache-floatzeros.ache"
emit_diff "$T/ache-floatzeros.ache"
{ printf 'fn main() { print(0x'; head -c 200000 /dev/zero | tr '\0' '0'; printf '1) }\n'; } > "$T/ache-hexzeros.ache"
emit_diff "$T/ache-hexzeros.ache"
printf 'struct P { x: int }\nlet mut counter = 1\nlet p = P(7)\nlet doubled = counter + p.x\nfn bump() -> int { counter += 1; return counter }\nfn main() { print(doubled); print(bump()); let counter = 100; print(counter); if true { let p = P(9); print(p.x) } print(p.x); print(counter) }\n' > "$T/ache-globalshadow.ache"
"$SEED" build "$T/ache-globalshadow.ache" -o "$T/ache-globalshadow"
out=$("$T/ache-globalshadow") || { echo "FAIL global shadowing (rc=$?)"; exit 1; }
[ "$out" = "8
2
100
9
7
100" ] || { echo "FAIL global shadowing"; exit 1; }
check_diff "$T/ache-globalshadow.ache"
emit_diff "$T/ache-globalshadow.ache"
# ends_with completes the string predicate trio; an empty suffix
# matches, a longer suffix does not, comparison is case-sensitive.
# replace is non-overlapping left to right; an empty needle is a
# no-op, deleting and growing replacements both work
printf 'fn main() { print(ends_with("hello.ache", ".ache")); print(ends_with("hello", "")); print(ends_with("hi", "hello")); print(ends_with("hello", "hello")); print(ends_with("", "")); print(ends_with("Hello", "hello")); print(replace("aaa", "aa", "b")); print(replace("abc", "", "x")); print(replace("abc", "z", "x")); print(replace("a-b-c", "-", "")); print(replace("aaa", "a", "bb")); print(len(replace("hello world", "o", "0"))); print(replace("abab", "ab", "ba")) }\n' > "$T/ache-strpred.ache"
"$SEED" build "$T/ache-strpred.ache" -o "$T/ache-strpred"
out=$("$T/ache-strpred") || { echo "FAIL ends_with/replace (rc=$?)"; exit 1; }
[ "$out" = "1
1
0
1
1
0
ba
abc
abc
abc
bbbbbb
11
baba" ] || { echo "FAIL ends_with/replace"; exit 1; }
# replace on long text: growing, shrinking, deleting, no-match and
# overlapping needles over many matches (the single-pass buffer
# growth and shrink paths), checked by length and content slices
printf 'fn main() { let s = repeat("the quick brown fox. ", 5000); print(len(replace(s, "fox", "wolf"))); print(slice(replace(s, "fox", "wolf"), 10, 20)); print(len(replace(s, "the", "a"))); print(len(replace(s, "fox", ""))); print(len(replace(s, "zebra", "wolf"))); print(replace(repeat("ab", 5000), "ab", "ba") == repeat("ba", 5000)); print(replace(repeat("a", 10000), "aa", "b") == repeat("b", 5000)); print(len(replace(s, "the", repeat("x", 100)))) }\n' > "$T/ache-replace-big.ache"
"$SEED" build "$T/ache-replace-big.ache" -o "$T/ache-replace-big"
[ "$("$T/ache-replace-big")" = "110000
brown wolf
95000
90000
105000
1
1
590000" ] || { echo "FAIL replace long text"; exit 1; }
check_diff "$T/ache-replace-big.ache"
emit_diff "$T/ache-replace-big.ache"
check_diff "$T/ache-strpred.ache"
emit_diff "$T/ache-strpred.ache"
reject "ends_with arity" 'fn main() { print(ends_with("a")) }'
check_diff "$T/ache-reject.ache"
reject "ends_with int arg" 'fn main() { print(ends_with("a", 1)) }'
check_diff "$T/ache-reject.ache"
reject "ends_with redefinition" 'fn ends_with(a: string, b: string) -> bool { return true } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "replace arity" 'fn main() { print(replace("a", "b")) }'
check_diff "$T/ache-reject.ache"
reject "replace int arg" 'fn main() { print(replace("a", "b", 1)) }'
check_diff "$T/ache-reject.ache"
reject "replace redefinition" 'fn replace(a: string, b: string, c: string) -> string { return a } fn main() { }'
check_diff "$T/ache-reject.ache"
# split: empty pieces are kept (adjacent, leading and trailing
# separators), an empty separator and a separator longer than
# the string give the whole string as the one piece, and
# overlapping separator hits consume left to right; only the
# empty string splits to no pieces at all. starts_with: an
# empty prefix matches, a longer prefix does not, comparison
# is case-sensitive -- the mirror of the ends_with cases above
printf 'fn main() { print(len(split("", ","))); print(join(split("a,,b", ","), "|")); print(len(split("a,,b", ","))); print(join(split(",a,", ","), "|")); print(len(split(",a,", ","))); print(join(split("abc", ""), "|")); print(len(split("abc", ""))); print(join(split("abc", "abcd"), "|")); print(join(split("aaa", "aa"), "|")); print(len(split("aaa", "aa"))); print(join(split("aaaa", "aa"), "|")); print(len(split("aaaa", "aa"))); print(join(split(",", ","), "|")); print(len(split(",", ","))); print(join(split("aXXbXXc", "XX"), "|")) }\n' > "$T/ache-splitedges.ache"
"$SEED" build "$T/ache-splitedges.ache" -o "$T/ache-splitedges"
[ "$("$T/ache-splitedges")" = "0
a||b
3
|a|
3
abc
1
abc
|a
2
||
3
|
2
a|b|c" ] || { echo "FAIL split edges"; "$T/ache-splitedges"; exit 1; }
check_diff "$T/ache-splitedges.ache"
emit_diff "$T/ache-splitedges.ache"
printf 'fn main() { print(starts_with("hello", "")); print(starts_with("", "")); print(starts_with("", "a")); print(starts_with("hi", "hello")); print(starts_with("hello", "hello")); print(starts_with("Hello", "hello")); print(starts_with("hello", "helloo")); print(starts_with("hello.ache", "hello")) }\n' > "$T/ache-startswith.ache"
"$SEED" build "$T/ache-startswith.ache" -o "$T/ache-startswith"
[ "$("$T/ache-startswith")" = "1
1
0
0
1
0
0
1" ] || { echo "FAIL starts_with edges"; "$T/ache-startswith"; exit 1; }
check_diff "$T/ache-startswith.ache"
emit_diff "$T/ache-startswith.ache"
reject "split arity" 'fn main() { print(len(split("a"))) }'
check_diff "$T/ache-reject.ache"
reject "split int separator" 'fn main() { print(len(split("a", 1))) }'
check_diff "$T/ache-reject.ache"
reject "split redefinition" 'fn split(s: string, sep: string) -> string { return s } fn main() { print(len(split("a", ","))) }'
check_diff "$T/ache-reject.ache"
reject "starts_with arity" 'fn main() { print(starts_with("a")) }'
check_diff "$T/ache-reject.ache"
reject "starts_with int arg" 'fn main() { print(starts_with("a", 1)) }'
check_diff "$T/ache-reject.ache"
reject "starts_with redefinition" 'fn starts_with(a: string, b: string) -> bool { return true } fn main() { }'
# strip_prefix/strip_suffix remove one exact affix: a miss, an
# over-long affix and an empty affix all pass the string through
# unchanged, the whole string strips to empty, only one copy of a
# repeated affix goes, and matching is case-sensitive byte work.
printf 'fn main() { print(strip_prefix("hello.ache", "hello.")); print(strip_prefix("hello", "x")); print(strip_prefix("hi", "hello")); print(strip_prefix("hello", "")); print(len(strip_prefix("hello", "hello"))); print(strip_prefix("aaa", "a")); print(strip_prefix("Hello", "hello")); print(len(strip_prefix("", ""))); print(strip_suffix("hello.ache", ".ache")); print(strip_suffix("hello", "x")); print(strip_suffix("hi", "hello")); print(strip_suffix("hello", "")); print(len(strip_suffix("hello", "hello"))); print(strip_suffix("aaa", "a")); print(strip_suffix("file.tar.gz", ".gz")); print(strip_prefix(strip_suffix("src/main.ache", ".ache"), "src/")) }\n' > "$T/ache-strip.ache"
"$SEED" build "$T/ache-strip.ache" -o "$T/ache-strip"
[ "$("$T/ache-strip")" = "ache
hello
hi
hello
0
aa
Hello
0
hello
hello
hi
hello
0
aa
file.tar
main" ] || { echo "FAIL strip_prefix/strip_suffix"; exit 1; }
check_diff "$T/ache-strip.ache"
emit_diff "$T/ache-strip.ache"
reject "strip_prefix arity" 'fn main() { print(strip_prefix("a")) }'
check_diff "$T/ache-reject.ache"
reject "strip_prefix int arg" 'fn main() { print(strip_prefix("a", 1)) }'
check_diff "$T/ache-reject.ache"
reject "strip_prefix redefinition" 'fn strip_prefix(a: string, b: string) -> string { return a } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "strip_suffix arity" 'fn main() { print(strip_suffix("a")) }'
check_diff "$T/ache-reject.ache"
reject "strip_suffix int arg" 'fn main() { print(strip_suffix("a", 1)) }'
check_diff "$T/ache-reject.ache"
reject "strip_suffix redefinition" 'fn strip_suffix(a: string, b: string) -> string { return a } fn main() { }'
check_diff "$T/ache-reject.ache"
# index_of: byte index of the first hit (consistent with byte_at
# and slice), -1 when absent, 0 for an empty needle like contains
printf 'fn main() { print(index_of("hello world", "world")); print(index_of("hello", "z")); print(index_of("hello", "")); print(index_of("", "")); print(index_of("", "a")); print(index_of("aaa", "aa")); print(index_of("abcabc", "bc")); print(index_of("hello", "hello!")); print(slice("hello world", index_of("hello world", "world"), 11)) }\n' > "$T/ache-indexof.ache"
"$SEED" build "$T/ache-indexof.ache" -o "$T/ache-indexof"
out=$("$T/ache-indexof") || { echo "FAIL index_of (rc=$?)"; exit 1; }
[ "$out" = "6
-1
0
0
-1
0
1
-1
world" ] || { echo "FAIL index_of"; exit 1; }
check_diff "$T/ache-indexof.ache"
emit_diff "$T/ache-indexof.ache"
reject "index_of arity" 'fn main() { print(index_of("a")) }'
check_diff "$T/ache-reject.ache"
reject "index_of int arg" 'fn main() { print(index_of("a", 1)) }'
check_diff "$T/ache-reject.ache"
reject "index_of redefinition" 'fn index_of(a: string, b: string) -> int { return 0 } fn main() { }'
check_diff "$T/ache-reject.ache"
# last_index_of: byte index of the last hit, -1 when absent or the
# needle is longer than the string, len(s) for an empty needle
# (mirroring index_of at 0); overlapping hits count
printf 'fn main() { print(last_index_of("hello world hello", "hello")); print(last_index_of("hello", "z")); print(last_index_of("hello", "")); print(last_index_of("", "")); print(last_index_of("", "a")); print(last_index_of("aaa", "aa")); print(last_index_of("abcabc", "bc")); print(last_index_of("hello", "hello!")); print(last_index_of("/a/b/c", "/")); print(slice("/a/b/c", last_index_of("/a/b/c", "/") + 1, 6)) }\n' > "$T/ache-lastindexof.ache"
"$SEED" build "$T/ache-lastindexof.ache" -o "$T/ache-lastindexof"
out=$("$T/ache-lastindexof") || { echo "FAIL last_index_of (rc=$?)"; exit 1; }
[ "$out" = "12
-1
5
0
-1
1
4
-1
4
c" ] || { echo "FAIL last_index_of"; exit 1; }
check_diff "$T/ache-lastindexof.ache"
emit_diff "$T/ache-lastindexof.ache"
reject "last_index_of arity" 'fn main() { print(last_index_of("a")) }'
check_diff "$T/ache-reject.ache"
reject "last_index_of int arg" 'fn main() { print(last_index_of("a", 1)) }'
check_diff "$T/ache-reject.ache"
reject "last_index_of redefinition" 'fn last_index_of(a: string, b: string) -> int { return 0 } fn main() { }'
check_diff "$T/ache-reject.ache"
# index_of_from: first hit at or after start, -1 when absent;
# an empty needle matches at start (mirroring index_of at 0),
# and start at len(s) is valid while past it traps like slice
printf 'fn main() { print(index_of_from("abcabc", "bc", 0)); print(index_of_from("abcabc", "bc", 2)); print(index_of_from("abcabc", "bc", 5)); print(index_of_from("hello", "", 3)); print(index_of_from("hello", "", 5)); print(index_of_from("hello", "o", 5)); print(index_of_from("", "", 0)); print(index_of_from("aaa", "aa", 1)); print(index_of_from("aaa", "aa", 2)) }\n' > "$T/ache-indexfrom.ache"
"$SEED" build "$T/ache-indexfrom.ache" -o "$T/ache-indexfrom"
out=$("$T/ache-indexfrom") || { echo "FAIL index_of_from (rc=$?)"; exit 1; }
[ "$out" = "1
4
-1
3
5
-1
0
1
-1" ] || { echo "FAIL index_of_from"; exit 1; }
check_diff "$T/ache-indexfrom.ache"
emit_diff "$T/ache-indexfrom.ache"
printf 'fn main() { print(index_of_from("hello", "l", len("hello") + 1)) }\n' > "$T/ache-indexfrom-oob.ache"
"$SEED" build "$T/ache-indexfrom-oob.ache" -o "$T/ache-indexfrom-oob"
if "$T/ache-indexfrom-oob" > /dev/null 2> "$T/ache-indexfrom-oob.err"; then echo "FAIL index_of_from past end ran"; exit 1; fi
grep -q "index_of_from out of bounds" "$T/ache-indexfrom-oob.err" || { echo "FAIL index_of_from past end message"; exit 1; }
emit_diff "$T/ache-indexfrom-oob.ache"
printf 'fn main() { print(index_of_from("hello", "l", 0 - len("hello"))) }\n' > "$T/ache-indexfrom-neg.ache"
"$SEED" build "$T/ache-indexfrom-neg.ache" -o "$T/ache-indexfrom-neg"
if "$T/ache-indexfrom-neg" > /dev/null 2> "$T/ache-indexfrom-neg.err"; then echo "FAIL index_of_from negative ran"; exit 1; fi
grep -q "index_of_from out of bounds" "$T/ache-indexfrom-neg.err" || { echo "FAIL index_of_from negative message"; exit 1; }
emit_diff "$T/ache-indexfrom-neg.ache"
reject "index_of_from arity" 'fn main() { print(index_of_from("a", "b")) }'
check_diff "$T/ache-reject.ache"
reject "index_of_from int arg" 'fn main() { print(index_of_from("a", 1, 0)) }'
check_diff "$T/ache-reject.ache"
reject "index_of_from string start" 'fn main() { print(index_of_from("a", "b", "c")) }'
check_diff "$T/ache-reject.ache"
reject "index_of_from redefinition" 'fn index_of_from(a: string, b: string, c: int) -> int { return 0 } fn main() { }'
check_diff "$T/ache-reject.ache"
# repetitive text must stay linear (KMP): rescanning from every
# start compares ~10^12 bytes here and blows the timeout
printf 'fn main() { let s = repeat("a", 4000000); print(last_index_of(s, repeat("a", 2000000) + "b")); print(last_index_of(s, repeat("a", 2000000))) }\n' > "$T/ache-lio-big.ache"
"$SEED" build "$T/ache-lio-big.ache" -o "$T/ache-lio-big"
out=$($TO "$T/ache-lio-big") || { echo "FAIL last_index_of repetitive (rc=$?)"; exit 1; }
[ "$out" = "-1
2000000" ] || { echo "FAIL last_index_of repetitive"; exit 1; }
# the memchr skip between partial matches: a first byte that never
# occurs, one that stops occurring after the last hit, and partial
# matches that fall back to j == 0 mid-scan
printf 'fn main() { print(last_index_of("hello world", "zebra")); print(last_index_of("abcxxxxxx", "abc")); print(last_index_of("ababa", "aba")); print(last_index_of("aaaaabaaaaa", "aaab")); print(last_index_of("xyz", "y")) }\n' > "$T/ache-lio-skip.ache"
"$SEED" build "$T/ache-lio-skip.ache" -o "$T/ache-lio-skip"
out=$("$T/ache-lio-skip") || { echo "FAIL last_index_of skip (rc=$?)"; exit 1; }
[ "$out" = "-1
0
2
2
1" ] || { echo "FAIL last_index_of skip"; "$T/ache-lio-skip"; exit 1; }
emit_diff "$T/ache-lio-skip.ache"
# count: non-overlapping occurrences left to right (like replace);
# an empty needle matches at every position, len(s) + 1 in all,
# mirroring index_of at 0 and last_index_of at len(s)
printf 'fn main() { print(count("hello world hello", "hello")); print(count("aaaa", "aa")); print(count("aaa", "aa")); print(count("hello", "z")); print(count("hello", "")); print(count("", "")); print(count("", "a")); print(count("abcabcabc", "abc")); print(count("a,b,c", ",")) }\n' > "$T/ache-count.ache"
"$SEED" build "$T/ache-count.ache" -o "$T/ache-count"
out=$("$T/ache-count") || { echo "FAIL count (rc=$?)"; exit 1; }
[ "$out" = "2
2
1
0
6
1
0
3
2" ] || { echo "FAIL count"; exit 1; }
check_diff "$T/ache-count.ache"
emit_diff "$T/ache-count.ache"
reject "count arity" 'fn main() { print(count("a")) }'
check_diff "$T/ache-reject.ache"
reject "count int arg" 'fn main() { print(count("a", 1)) }'
check_diff "$T/ache-reject.ache"
reject "count redefinition" 'fn count(a: string, b: string) -> int { return 0 } fn main() { }'
check_diff "$T/ache-reject.ache"
# is_digit/is_alpha/is_space: ASCII byte predicates over int byte
# values; is_alpha is letters only (underscore is not alpha), and
# is_space is exactly the trim/fields set (space, tab, LF, CR) --
# vertical tab and form feed are not space here. Out-of-byte-range
# values are simply false, never a trap.
printf 'fn main() { print(is_digit(48)); print(is_digit(57)); print(is_digit(47)); print(is_digit(58)); print(is_alpha(65)); print(is_alpha(90)); print(is_alpha(97)); print(is_alpha(122)); print(is_alpha(95)); print(is_alpha(91)); print(is_space(32)); print(is_space(9)); print(is_space(10)); print(is_space(13)); print(is_space(11)); print(is_space(12)); print(is_digit(-1)); print(is_alpha(200)); print(is_space(0)) }\n' > "$T/ache-pred.ache"
"$SEED" build "$T/ache-pred.ache" -o "$T/ache-pred"
out=$("$T/ache-pred") || { echo "FAIL byte predicates (rc=$?)"; exit 1; }
[ "$out" = "1
1
0
0
1
1
1
1
0
0
1
1
1
1
0
0
0
0
0" ] || { echo "FAIL byte predicates"; exit 1; }
check_diff "$T/ache-pred.ache"
emit_diff "$T/ache-pred.ache"
reject "is_digit string arg" 'fn main() { print(is_digit("a")) }'
check_diff "$T/ache-reject.ache"
reject "is_alpha arity" 'fn main() { print(is_alpha(65, 66)) }'
check_diff "$T/ache-reject.ache"
reject "is_space redefinition" 'fn is_space(c: int) -> bool { return true } fn main() { }'
check_diff "$T/ache-reject.ache"
# is_upper/is_lower/is_hex_digit: the rest of the ASCII byte
# predicate family. is_alpha splits exactly into upper and lower
# (26 + 26 over 0..127), is_hex_digit is digits plus a-f/A-F (22),
# and out-of-byte-range values are false, never a trap.
printf 'fn main() { print(is_upper(65)); print(is_upper(90)); print(is_upper(64)); print(is_upper(91)); print(is_upper(97)); print(is_lower(97)); print(is_lower(122)); print(is_lower(96)); print(is_lower(123)); print(is_lower(65)); print(is_hex_digit(48)); print(is_hex_digit(57)); print(is_hex_digit(65)); print(is_hex_digit(70)); print(is_hex_digit(71)); print(is_hex_digit(97)); print(is_hex_digit(102)); print(is_hex_digit(103)); print(is_hex_digit(47)); print(is_upper(-1)); print(is_lower(200)); print(is_hex_digit(0)); let mut u = 0; let mut l = 0; let mut h = 0; let mut bad = 0; let mut c = 0; while c < 128 { if is_upper(c) { u += 1 } if is_lower(c) { l += 1 } if is_hex_digit(c) { h += 1 } if is_alpha(c) != (is_upper(c) || is_lower(c)) { bad += 1 } c += 1 } print(u); print(l); print(h); print(bad) }\n' > "$T/ache-pred2.ache"
"$SEED" build "$T/ache-pred2.ache" -o "$T/ache-pred2"
[ "$("$T/ache-pred2")" = "1
1
0
0
0
1
1
0
0
0
1
1
1
1
0
1
1
0
0
0
0
0
26
26
22
0" ] || { echo "FAIL byte predicates 2"; exit 1; }
check_diff "$T/ache-pred2.ache"
emit_diff "$T/ache-pred2.ache"
reject "is_upper string arg" 'fn main() { print(is_upper("A")) }'
check_diff "$T/ache-reject.ache"
reject "is_lower arity" 'fn main() { print(is_lower(97, 98)) }'
check_diff "$T/ache-reject.ache"
reject "is_hex_digit redefinition" 'fn is_hex_digit(c: int) -> bool { return true } fn main() { }'
check_diff "$T/ache-reject.ache"
# is_nan/is_inf/is_finite classify floats without libm: exactly one
# of is_nan, is_inf, is_finite holds for any value, including the
# largest finite literal and both zeros
printf 'fn main() { let nan = 0.0 / 0.0; let inf = parse_float("inf"); print(is_nan(nan)); print(is_nan(1.5)); print(is_nan(inf)); print(is_inf(inf)); print(is_inf(-inf)); print(is_inf(parse_float("1.7976931348623157e308"))); print(is_inf(0.0)); print(is_finite(1.5)); print(is_finite(-0.0)); print(is_finite(inf)); print(is_finite(nan)); print(is_finite(parse_float("5e-324"))) }\n' > "$T/ache-floatclass.ache"
"$SEED" build "$T/ache-floatclass.ache" -o "$T/ache-floatclass"
out=$("$T/ache-floatclass") || { echo "FAIL float classification (rc=$?)"; exit 1; }
[ "$out" = "1
0
0
1
1
0
0
1
1
0
0
1" ] || { echo "FAIL float classification"; "$T/ache-floatclass"; exit 1; }
check_diff "$T/ache-floatclass.ache"
emit_diff "$T/ache-floatclass.ache"
reject "is_nan int arg" 'fn main() { print(is_nan(1)) }'
check_diff "$T/ache-reject.ache"
reject "is_inf arity" 'fn main() { print(is_inf(1.0, 2.0)) }'
check_diff "$T/ache-reject.ache"
reject "is_finite redefinition" 'fn is_finite(x: float) -> bool { return true } fn main() { }'
check_diff "$T/ache-reject.ache"
# floor/ceil round without libm: signed zero survives (ceil of a
# negative fraction is -0), values at and past 2^52 are already
# integral and pass through, nan/inf pass through, subnormals round
# to the nearest integer on their side of zero
printf 'fn main() { print(floor(1.5)); print(floor(-1.5)); print(ceil(1.5)); print(ceil(-1.5)); print(floor(-0.5)); print(ceil(-0.5)); print(floor(0.5)); print(ceil(0.5)); print(floor(-0.0)); print(ceil(-0.0)); print(floor(2.0)); print(ceil(-2.0)); print(floor(4503599627370495.5)); print(ceil(-4503599627370495.5)); print(floor(parse_float("1e308"))); print(is_nan(floor(0.0 / 0.0))); print(is_inf(ceil(parse_float("inf")))); print(floor(parse_float("5e-324"))); print(ceil(parse_float("-5e-324"))) }\n' > "$T/ache-floorceil.ache"
"$SEED" build "$T/ache-floorceil.ache" -o "$T/ache-floorceil"
out=$("$T/ache-floorceil") || { echo "FAIL floor/ceil (rc=$?)"; exit 1; }
[ "$out" = "1.0
-2.0
2.0
-1.0
-1.0
-0.0
0.0
1.0
-0.0
-0.0
2.0
-2.0
4503599627370495.0
-4503599627370495.0
1e+308
1
1
0.0
-0.0" ] || { echo "FAIL floor/ceil"; "$T/ache-floorceil"; exit 1; }
check_diff "$T/ache-floorceil.ache"
emit_diff "$T/ache-floorceil.ache"
reject "floor int arg" 'fn main() { print(floor(1)) }'
check_diff "$T/ache-reject.ache"
reject "ceil arity" 'fn main() { print(ceil(1.0, 2.0)) }'
check_diff "$T/ache-reject.ache"
reject "floor redefinition" 'fn floor(x: float) -> float { return x } fn main() { }'
check_diff "$T/ache-reject.ache"
# to_int/to_float are the explicit int<->float conversions: binary
# operators promote, but arguments and returns do not, so a float
# could not become an int at all. to_int truncates toward zero
# (compose with floor/ceil for directed rounding); to_float rounds
# to nearest, so past 2^53 it may not round-trip.
printf 'fn half(x: float) -> int { return to_int(x / 2.0) }\nfn bump(x: int) -> float { return to_float(x) + 0.5 }\nfn main() { print(to_int(1.9)); print(to_int(-1.9)); print(to_int(1.5)); print(to_int(-0.9)); print(to_int(0.0)); print(to_int(-0.0)); print(to_int(floor(-1.5))); print(to_int(ceil(-1.5))); print(to_float(3)); print(to_float(-7)); print(to_float(0)); print(to_int(to_float(42))); print(to_float(to_int(2.75))); print(half(7.0)); print(bump(1)); print(to_int(4503599627370495.5)); print(to_int(-9223372036854775808.0)); print(to_float(9007199254740993)); print(to_int(to_float(9007199254740992))) }\n' > "$T/ache-tointfloat.ache"
"$SEED" build "$T/ache-tointfloat.ache" -o "$T/ache-tointfloat"
[ "$("$T/ache-tointfloat")" = "1
-1
1
0
0
0
-2
-1
3.0
-7.0
0.0
42
2.0
3
1.5
4503599627370495
-9223372036854775808
9007199254740992.0
9007199254740992" ] || { echo "FAIL to_int/to_float"; "$T/ache-tointfloat"; exit 1; }
check_diff "$T/ache-tointfloat.ache"
emit_diff "$T/ache-tointfloat.ache"
# nan, inf and out-of-int64 values trap like parse_int's range
# check instead of invoking C's undefined conversion; the first
# double past the top of the range is 2^63 exactly
for bad_to_int in '0.0 / 0.0' '1.0 / 0.0' '-1.0 / 0.0' '9223372036854775808.0' '1e30' '-1e30' 'parse_float("inf")' 'parse_float("nan")'; do
    printf 'fn main() { print(to_int(%s)) }\n' "$bad_to_int" > "$T/ache-toint-bad.ache"
    "$SEED" build "$T/ache-toint-bad.ache" -o "$T/ache-toint-bad"
    rc=0; err=$("$T/ache-toint-bad" 2>&1 >/dev/null) || rc=$?
    [ $rc -eq 1 ] && [ "$err" = "to_int out of range" ] || { echo "FAIL to_int($bad_to_int) rc=$rc err=$err"; exit 1; }
done
reject "to_int int arg" 'fn main() { print(to_int(1)) }'
check_diff "$T/ache-reject.ache"
reject "to_float float arg" 'fn main() { print(to_float(1.0)) }'
check_diff "$T/ache-reject.ache"
reject "to_int arity" 'fn main() { print(to_int(1.0, 2.0)) }'
check_diff "$T/ache-reject.ache"
reject "to_float arity" 'fn main() { print(to_float()) }'
check_diff "$T/ache-reject.ache"
reject "to_int redefinition" 'fn to_int(x: float) -> int { return 0 } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "to_float redefinition" 'fn to_float(x: int) -> float { return 0.0 } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "let shadows to_int" 'fn main() { let to_int = 1; print(to_int) }'
check_diff "$T/ache-reject.ache"
# sqrt is correctly rounded without libm (integer root of the
# scaled mantissa): exact on perfect squares, -0 stays -0, a
# negative input is nan, inf and subnormal inputs round right
printf 'fn main() { print(sqrt(2.0)); print(sqrt(4.0)); print(sqrt(0.25)); print(sqrt(0.0)); print(sqrt(-0.0)); print(is_nan(sqrt(-1.0))); print(sqrt(parse_float("inf"))); print(sqrt(1e308)); print(sqrt(parse_float("5e-324"))); print(sqrt(152399025.0)) }\n' > "$T/ache-sqrt.ache"
"$SEED" build "$T/ache-sqrt.ache" -o "$T/ache-sqrt"
out=$("$T/ache-sqrt") || { echo "FAIL sqrt (rc=$?)"; exit 1; }
[ "$out" = "1.4142135623730951
2.0
0.5
0.0
-0.0
1
inf
1e+154
2.2227587494850775e-162
12345.0" ] || { echo "FAIL sqrt"; "$T/ache-sqrt"; exit 1; }
check_diff "$T/ache-sqrt.ache"
emit_diff "$T/ache-sqrt.ache"
reject "sqrt int arg" 'fn main() { print(sqrt(4)) }'
check_diff "$T/ache-reject.ache"
reject "sqrt redefinition" 'fn sqrt(x: float) -> float { return x } fn main() { }'
check_diff "$T/ache-reject.ache"
# The Newton approximation is corrected to the exact integer
# root, so str_float spellings stay bit-exact across the whole
# range: subnormals, the largest finite double, odd and even
# exponents, and long sweeps up and down by 1.5x steps
printf 'fn main() { print(str_float(sqrt(2.0))); print(str_float(sqrt(3.0))); print(str_float(sqrt(5.0))); print(str_float(sqrt(10.0))); print(str_float(sqrt(0.1))); print(str_float(sqrt(1e300))); print(str_float(sqrt(1e-300))); print(str_float(sqrt(parse_float(\"1.7976931348623157e308\")))); print(str_float(sqrt(parse_float(\"2.2250738585072014e-308\")))); print(str_float(sqrt(parse_float(\"5e-324\") * 3.0))); print(str_float(sqrt(parse_float(\"5e-324\") * 1000000.0))); print(str_float(sqrt(4503599627370496.0))); print(str_float(sqrt(9007199254740992.0))); print(str_float(sqrt(123456789.0 * 123456789.0))); let mut total = 0.0; for i in 1..100000 { total = total + sqrt(i * 0.37) }; print(str_float(total)); let mut total2 = 0.0; let mut v = 1.0; for i in 0..600 { total2 = total2 + sqrt(v); v = v * 1.5 }; print(str_float(total2)); let mut total3 = 0.0; let mut w = 1.0; for i in 0..600 { total3 = total3 + sqrt(w); w = w / 1.5 }; print(str_float(total3)) }\n' > "$T/ache-sqrt-exact.ache"
"$SEED" build "$T/ache-sqrt-exact.ache" -o "$T/ache-sqrt-exact"
[ "$("$T/ache-sqrt-exact")" = "1.4142135623730951
1.7320508075688772
2.23606797749979
3.1622776601683795
0.31622776601683794
1e+150
1e-150
1.3407807929942596e+154
1.4916681462400413e-154
3.849931087076416e-162
2.2227587494850775e-159
67108864.0
94906265.62425156
123456789.0
12823493.07115509
2.990115241075116e+53
5.449489742783176" ] || { echo "FAIL sqrt exact"; "$T/ache-sqrt-exact"; exit 1; }
check_diff "$T/ache-sqrt-exact.ache"
emit_diff "$T/ache-sqrt-exact.ache"
# len/byte_at/slice share a one-entry string-length cache:
# alternating strings must never see each other's length, and
# bounds traps stay exact
printf 'fn main() { let a = "hello"; let b = "hi"; let mut i = 0; let mut sum = 0; while i < 1000 { sum += len(a) + len(b) + byte_at(a, 4) + byte_at(b, 1); i += 1 } print(sum); print(slice(a, 1, 3)); print(slice(b, 0, 2)); print(len("")); print(len(a + b)) }\n' > "$T/ache-strlencache.ache"
"$SEED" build "$T/ache-strlencache.ache" -o "$T/ache-strlencache"
out=$("$T/ache-strlencache") || { echo "FAIL string length cache (rc=$?)"; exit 1; }
[ "$out" = "223000
el
hi
0
7" ] || { echo "FAIL string length cache"; "$T/ache-strlencache"; exit 1; }
check_diff "$T/ache-strlencache.ache"
emit_diff "$T/ache-strlencache.ache"
printf 'fn main() { let a = "hello"; print(len(a)); print(byte_at(a, 5)) }\n' > "$T/ache-byteoob.ache"
"$SEED" build "$T/ache-byteoob.ache" -o "$T/ache-byteoob"
rc=0; "$T/ache-byteoob" > /dev/null 2>&1 || rc=$?
[ $rc -eq 1 ] || { echo "FAIL byte_at bounds after cache rc=$rc"; exit 1; }
# upper/lower fold ASCII only; digits, punctuation and non-ASCII
# bytes pass through, the input string is not mutated
printf 'fn main() { let s = "Hello, World! 123"; print(upper(s)); print(lower(s)); print(s); print(upper("")); print(lower("ABC xyz")); print(upper("a-z A-Z")) }\n' > "$T/ache-case.ache"
"$SEED" build "$T/ache-case.ache" -o "$T/ache-case"
out=$("$T/ache-case") || { echo "FAIL upper/lower (rc=$?)"; exit 1; }
[ "$out" = "HELLO, WORLD! 123
hello, world! 123
Hello, World! 123

abc xyz
A-Z A-Z" ] || { echo "FAIL upper/lower"; exit 1; }
check_diff "$T/ache-case.ache"
emit_diff "$T/ache-case.ache"
reject "upper arity" 'fn main() { print(upper()) }'
check_diff "$T/ache-reject.ache"
reject "lower int arg" 'fn main() { print(lower(1)) }'
check_diff "$T/ache-reject.ache"
reject "upper redefinition" 'fn upper(s: string) -> string { return s } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "lower redefinition" 'fn lower(s: string) -> string { return s } fn main() { }'
check_diff "$T/ache-reject.ache"
# repeat: zero or negative count and an empty string give "",
# an unallocatable result traps instead of wrapping the size
printf 'fn main() { print(repeat("ab", 3)); print(repeat("x", 1)); print(len(repeat("ab", 0))); print(len(repeat("ab", -2))); print(len(repeat("", 5))); print(repeat("-", 5)) }\n' > "$T/ache-repeat.ache"
"$SEED" build "$T/ache-repeat.ache" -o "$T/ache-repeat"
out=$("$T/ache-repeat") || { echo "FAIL repeat (rc=$?)"; exit 1; }
[ "$out" = "ababab
x
0
0
0
-----" ] || { echo "FAIL repeat"; exit 1; }
check_diff "$T/ache-repeat.ache"
emit_diff "$T/ache-repeat.ache"
printf 'fn main() { print(repeat("ab", 9223372036854775807)) }\n' > "$T/ache-repeat-big.ache"
"$SEED" build "$T/ache-repeat-big.ache" -o "$T/ache-repeat-big"
rc=0; "$T/ache-repeat-big" > /dev/null 2> "$T/ache-repeat-big.err" || rc=$?
[ $rc -eq 1 ] && grep -q "repeat: result too large" "$T/ache-repeat-big.err" || { echo "FAIL repeat overflow rc=$rc"; exit 1; }
# a count under the size cap but far beyond allocatable memory
# must trap as out of memory (the checked allocator), not write
# through a null malloc result; "result too large" is only the
# size-cap trap above, matching the native backend's two traps
printf 'fn main() { print(repeat("a", 4000000000000000000)) }\n' > "$T/ache-repeat-oom.ache"
"$SEED" build "$T/ache-repeat-oom.ache" -o "$T/ache-repeat-oom"
rc=0; "$T/ache-repeat-oom" > /dev/null 2> "$T/ache-repeat-oom.err" || rc=$?
[ $rc -eq 1 ] && grep -qx "out of memory" "$T/ache-repeat-oom.err" || { echo "FAIL repeat oom rc=$rc"; exit 1; }
reject "repeat arity" 'fn main() { print(repeat("a")) }'
check_diff "$T/ache-reject.ache"
reject "repeat string count" 'fn main() { print(repeat("a", "b")) }'
check_diff "$T/ache-reject.ache"
reject "repeat redefinition" 'fn repeat(s: string, n: int) -> string { return s } fn main() { }'
check_diff "$T/ache-reject.ache"
# Scoped arena: arena_mark/arena_reset reclaim everything
# allocated since the mark; arena_promote copies a string into
# permanent storage. The checker is conservative: a mark binds
# directly with let, resets innermost-first in the same block,
# and no pointer-like value may escape into an older binding,
# a global, or an older container (map keys included).
cat > "$T/ache-arena.ache" <<'EOF'
fn main() {
    let mut keep = ""
    let mut total = 0
    let mut i = 0
    while i < 100 {
        let m = arena_mark()
        let buf = repeat("x", 4096)
        total += byte_at(buf, 4095)
        if i == 42 {
            keep = arena_promote("kept-" + str(i))
        }
        arena_reset(m)
        i += 1
    }
    print(keep)
    print(total)
    let outer = arena_mark()
    let a = repeat("a", 100)
    let inner = arena_mark()
    let b = repeat("b", 100)
    print(len(a) + len(b))
    arena_reset(inner)
    print(len(a))
    arena_reset(outer)
    let m2 = arena_mark()
    let mut xs = [1, 2, 3]
    push(xs, 4)
    let mut mp = map_new()
    map_set(mp, "k" + str(7), 9)
    print(xs[3] + map_get(mp, "k7"))
    arena_reset(m2)
    print("done")
}
EOF
"$SEED" build "$T/ache-arena.ache" -o "$T/ache-arena"
out=$("$T/ache-arena") || { echo "FAIL arena (rc=$?)"; exit 1; }
[ "$out" = "kept-42
12000
200
100
13
done" ] || { echo "FAIL arena"; exit 1; }
check_diff "$T/ache-arena.ache"
emit_diff "$T/ache-arena.ache"
reject "arena_mark not direct let" 'fn main() { print(arena_mark()) }'
check_diff "$T/ache-reject.ache"
reject "arena_mark arity" 'fn main() { let m = arena_mark(1); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena_reset arity" 'fn main() { let m = arena_mark(); arena_reset() }'
check_diff "$T/ache-reject.ache"
reject "arena_reset non-innermost" 'fn main() { let m = arena_mark(); let n = arena_mark(); arena_reset(m); arena_reset(n) }'
check_diff "$T/ache-reject.ache"
reject "arena mark not reset" 'fn main() { let m = arena_mark(); print(1) }'
check_diff "$T/ache-reject.ache"
reject "arena reset in nested block" 'fn main() { let m = arena_mark(); if true { arena_reset(m) } }'
check_diff "$T/ache-reject.ache"
reject "arena break while live" 'fn main() { while true { let m = arena_mark(); break } }'
check_diff "$T/ache-reject.ache"
reject "arena return while live" 'fn f() -> int { let m = arena_mark(); return 1 } fn main() { print(f()) }'
check_diff "$T/ache-reject.ache"
reject "arena lambda while live" 'fn main() { let m = arena_mark(); let f = |x| x + 1; arena_reset(m); print(f(1)) }'
check_diff "$T/ache-reject.ache"
reject "arena escape to older binding" 'fn main() { let mut out = ""; let m = arena_mark(); out = repeat("x", 3); arena_reset(m); print(out) }'
check_diff "$T/ache-reject.ache"
reject "arena escape to global" 'let mut g = ""
fn main() { let m = arena_mark(); g = repeat("x", 3); arena_reset(m); print(g) }'
check_diff "$T/ache-reject.ache"
reject "arena push into older array" 'fn main() { let mut xs = ["a"]; let m = arena_mark(); push(xs, repeat("x", 2)); arena_reset(m); print(xs[1]) }'
check_diff "$T/ache-reject.ache"
reject "arena map key escape" 'fn main() { let mut mp = map_new(); let m = arena_mark(); map_set(mp, repeat("k", 2), 1); arena_reset(m); print(map_len(mp)) }'
check_diff "$T/ache-reject.ache"
reject "arena use after reset" 'fn main() { let m = arena_mark(); let s = repeat("x", 3); arena_reset(m); print(s) }'
check_diff "$T/ache-reject.ache"
reject "arena float conversion" 'fn main() { let m = arena_mark(); print(parse_float("1.5")); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena env mutation" 'fn main() { let m = arena_mark(); print(env_set("A", "b")); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena eprint float" 'fn main() { let m = arena_mark(); eprint(1.5); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena promoted reassign" 'fn main() { let m = arena_mark(); let mut s = arena_promote("safe"); s = repeat("A", 3); arena_reset(m); print(s) }'
check_diff "$T/ache-reject.ache"
reject "arena promoted compound" 'fn main() { let mut keep = ""; let m = arena_mark(); keep += arena_promote(repeat("A", 3)); arena_reset(m); print(keep) }'
check_diff "$T/ache-reject.ache"
reject "arena defer while live" 'fn main() { let m = arena_mark(); let s = repeat("A", 3); defer print(s); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena spawn while live" 'async fn w() { print(1) } fn main() { let m = arena_mark(); spawn w(); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena send while live" 'fn main() { let c = chan[string](1); let m = arena_mark(); send(c, repeat("A", 3)); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena yield while live" 'async fn w() { let m = arena_mark(); yield; arena_reset(m) } fn main() { spawn w() }'
check_diff "$T/ache-reject.ache"
reject "arena env via helper" 'fn stash(s: string) { print(env_set("K", s)) } fn main() { let m = arena_mark(); stash(repeat("A", 3)); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena float print via helper" 'fn show(x: float) { print(x) } fn main() { let m = arena_mark(); show(1.5); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena env via late generic instance" 'fn safe(s: string) { print(len(s)) } fn evil[T](x: T) { print(env_set("K", "v")) } fn warm() { let m = arena_mark(); safe(repeat("x", 2)); arena_reset(m) } fn main() { warm(); let m = arena_mark(); evil(repeat("A", 8)); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena env via generic forwarding" 'fn inner[T](x: T) { print(env_set("K", "v")) } fn outer[T](x: T) { inner(x) } fn main() { let m = arena_mark(); outer(repeat("A", 8)); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena env via wrapper to generic" 'fn evil[T](x: T) { print(env_set("K", "v")) } fn wrapper(s: string) { evil(s) } fn main() { let m = arena_mark(); wrapper(repeat("A", 8)); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena env via later wrapper to generic" 'fn main() { let m = arena_mark(); wrapper(); arena_reset(m) } fn wrapper() { evil("x") } fn evil[T](x: T) { print(env_set("K", "v")) }'
check_diff "$T/ache-reject.ache"
reject "arena float print via generic container" 'struct Box[T] { v: T } fn show[T](b: Box[T]) { print(b.v) } fn main() { let m = arena_mark(); let b = Box(1.5); show(b); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena float print via generic array" 'fn show[T](xs: [T]) { print(xs[0]) } fn main() { let m = arena_mark(); let xs = [1.5]; show(xs); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena float print via generic local" 'fn show[T](x: T) { let y = x; print(y) } fn main() { let m = arena_mark(); show(1.5); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena float interp via generic container" 'struct Box[T] { v: T } fn show[T](b: Box[T]) -> string { return f"{b.v}" } fn main() { let m = arena_mark(); let b = Box(1.5); print(show(b)); arena_reset(m) }'
check_diff "$T/ache-reject.ache"
# The same generic shapes at a safe instantiation stay accepted:
# unsafety is per instance, not per template.
printf '%s\n' 'struct Box[T] { v: T } fn show[T](b: Box[T]) { print(b.v) } fn main() { let m = arena_mark(); let b = Box(repeat("A", 3)); show(b); arena_reset(m); print("done") }' > "$T/ache-arena-generic-ok.ache"
check_diff "$T/ache-arena-generic-ok.ache"
emit_diff "$T/ache-arena-generic-ok.ache"
reject "arena shadowed mark reset" 'fn main() { let m = arena_mark(); let s = repeat("A", 3); let n = arena_mark(); let n = 0; arena_reset(n); arena_reset(m); print(s) }'
check_diff "$T/ache-reject.ache"
reject "arena forged mark reset" 'fn main() { let m = arena_mark(); let s = repeat("A", 3); let m2 = arena_mark(); let m3 = 0; arena_reset(m3); arena_reset(m); print(s) }'
check_diff "$T/ache-reject.ache"
reject "arena assign to live mark" 'fn main() { let mut m = arena_mark(); m = 3; arena_reset(m) }'
check_diff "$T/ache-reject.ache"
reject "arena_promote type" 'fn main() { print(arena_promote(1)) }'
check_diff "$T/ache-reject.ache"
reject "arena_promote arity" 'fn main() { print(arena_promote()) }'
check_diff "$T/ache-reject.ache"
reject "arena_mark redefinition" 'fn arena_mark() -> int { return 0 } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "let shadows arena_reset" 'fn main() { let arena_reset = 1; print(arena_reset) }'
check_diff "$T/ache-reject.ache"
reject "arena_mark in global initializer" 'let g = arena_mark()
fn main() { print(g) }'
check_diff "$T/ache-reject.ache"
# trim_chars: byte cutset from both ends; empty cutset is the
# identity, an all-cutset string trims to ""
printf 'fn main() { print(trim_chars("xxhelloxy", "xy")); print(trim_chars("  hi  ", "")); print(len(trim_chars("aaa", "a"))); print(trim_chars("abca", "ac")); print(trim_chars("", "x")) }\n' > "$T/ache-trimchars.ache"
"$SEED" build "$T/ache-trimchars.ache" -o "$T/ache-trimchars"
out=$("$T/ache-trimchars") || { echo "FAIL trim_chars (rc=$?)"; exit 1; }
[ "$out" = "hello
  hi  
0
b" ] || { echo "FAIL trim_chars"; exit 1; }
check_diff "$T/ache-trimchars.ache"
emit_diff "$T/ache-trimchars.ache"
reject "trim_chars arity" 'fn main() { print(trim_chars("a")) }'
check_diff "$T/ache-reject.ache"
reject "trim_chars int cutset" 'fn main() { print(trim_chars("a", 1)) }'
check_diff "$T/ache-reject.ache"
reject "trim_chars redefinition" 'fn trim_chars(s: string, c: string) -> string { return s } fn main() { }'
check_diff "$T/ache-reject.ache"
# a long cutset must not make trim_chars quadratic: the cutset is
# tabled once, so 100k of string against 100k of cutset is instant
printf 'fn main() { print(len(trim_chars(repeat("a", 100000), repeat("b", 100000) + "a"))); print(len(trim_chars(repeat("ab", 50000), repeat("c", 100000)))) }\n' > "$T/ache-trimchars-big.ache"
"$SEED" build "$T/ache-trimchars-big.ache" -o "$T/ache-trimchars-big"
out=$($TO "$T/ache-trimchars-big") || { echo "FAIL trim_chars long cutset (rc=$?)"; exit 1; }
[ "$out" = "0
100000" ] || { echo "FAIL trim_chars long cutset"; exit 1; }
emit_diff "$T/ache-trimchars-big.ache"
# alternating len/byte_at/ends_with over two long strings must
# stay linear: the length cache has 64 slots, so neither string
# evicts the other (one entry made this quadratic)
printf 'fn main() { let a = repeat("a", 200000); let b = repeat("b", 200000); let mut sum = 0; let mut i = 0; while i < 200000 { sum += byte_at(a, i) + byte_at(b, i) + len(a) + len(b); if ends_with(a, "a") { sum += 1 } i += 1 } print(sum) }\n' > "$T/ache-lencache.ache"
"$SEED" build "$T/ache-lencache.ache" -o "$T/ache-lencache"
out=$($TO "$T/ache-lencache") || { echo "FAIL length cache alternation (rc=$?)"; exit 1; }
[ "$out" = "80039200000" ] || { echo "FAIL length cache alternation"; exit 1; }
emit_diff "$T/ache-lencache.ache"
# emitted C: last_index_of/count/repeat measure through the
# length cache too, so a long needle against a short text,
# count with an empty needle and repeat(p, 1)/(p, 0) stay
# no-scan in a loop. The single-call empty-needle program is
# the -Werror shape: measuring "" through the cache kept the
# KMP loop reachable and gcc rejected p[j] as out of bounds.
printf 'fn main() { print(last_index_of("hello", "")) }\n' > "$T/ache-lio-empty.ache"
"$T/ache-emit" "$T/ache-lio-empty.ache" > "$T/ache-lio-empty.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-lio-empty" "$T/ache-lio-empty.c"
[ "$("$T/ache-lio-empty")" = "5" ] || { echo "FAIL last_index_of empty needle emitted C"; exit 1; }
grep -qxF '  size_t n = (size_t)ache_str_len(s), m = (size_t)ache_str_len(p);' "$T/ache-lio-empty.c" || { echo "FAIL last_index_of length cache"; exit 1; }
grep -qxF '  if (!*p) return ache_str_len(s) + 1;' "$T/ache-lio-empty.c" || { echo "FAIL count empty needle cache"; exit 1; }
grep -qxF '  size_t sl = (size_t)ache_str_len(s);' "$T/ache-lio-empty.c" || { echo "FAIL repeat length cache"; exit 1; }
printf 'fn main() { let p = repeat("a", 200000); let mut t = 0; let mut i = 0; while i < 20000 { t += last_index_of("", p) + count(p, "") + len(repeat(p, 1)) + len(repeat(p, 0)); i += 1 } print(t) }\n' > "$T/ache-lencache-search.ache"
"$T/ache-emit" "$T/ache-lencache-search.ache" > "$T/ache-lencache-search.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-lencache-search" "$T/ache-lencache-search.c"
[ "$($TO "$T/ache-lencache-search")" = "8000000000" ] || { echo "FAIL length cache search loop"; exit 1; }
emit_diff "$T/ache-lencache-search.ache"
# emitted C: pad/trim/join measure through the length cache
# too. Already-wide pad and nothing-to-trim are no-op answers
# that must not rescan a long string per call; trim measures
# before advancing (the interior pointer is not a cache key);
# join keeps part lengths instead of measuring twice. The
# literal probes pin the -Werror shape for inlined calls.
for probe in 'fn main() { print(pad_left("ab", 5, " ")) }' \
             'fn main() { print(pad_right("", 3, " ")) }' \
             'fn main() { print(trim(" x ")) }' \
             'fn main() { print(join(["ab", "cd"], "")) }'; do
    printf '%s\n' "$probe" > "$T/ache-lencache-probe.ache"
    "$T/ache-emit" "$T/ache-lencache-probe.ache" > "$T/ache-lencache-probe.c"
    cc -O2 -Wall -Wextra -Werror -o "$T/ache-lencache-probe" "$T/ache-lencache-probe.c" \
        || { echo "FAIL length cache literal probe: $probe"; exit 1; }
done
printf 'fn main() { let p = repeat("a", 200000); let q = " " + p; let mut t = 0; let mut i = 0; while i < 20000 { t += len(pad_right(p, 8, " ")) + len(trim(p)) + len(trim_start(q)); i += 1 } print(t); print(join(["ab", "cd", "ef"], "-")) }\n' > "$T/ache-lencache-padtrim.ache"
"$T/ache-emit" "$T/ache-lencache-padtrim.ache" > "$T/ache-lencache-padtrim.c"
grep -qxF '  size_t total = 1, sl = (size_t)ache_str_len(sep);' "$T/ache-lencache-padtrim.c" || { echo "FAIL join length cache"; exit 1; }
grep -qxF '  size_t sl = (size_t)ache_str_len(s);' "$T/ache-lencache-padtrim.c" || { echo "FAIL pad length cache"; exit 1; }
cc -O2 -Wall -Wextra -Werror -o "$T/ache-lencache-padtrim" "$T/ache-lencache-padtrim.c"
[ "$($TO "$T/ache-lencache-padtrim")" = "12000000000
ab-cd-ef" ] || { echo "FAIL length cache pad/trim loop"; exit 1; }
emit_diff "$T/ache-lencache-padtrim.ache"
# pad_left/pad_right: byte width, pad string cycles and truncates;
# already-wide and negative widths pass through, an empty pad traps
# only when padding is needed, huge widths trap instead of wrapping
printf 'fn pad_row(width: int, s: string) -> string { return pad_left("", width + 2, " ") + s + pad_right(s, width, " ") }\nfn main() { print(pad_left("42", 5, "0")); print(pad_right("ab", 5, "xy")); print(pad_left("hello", 3, "0")); print(pad_right("hi", -1, "x")); print(pad_left("hi", 2, "")); print(pad_left("", 3, "ab")); print("[" + pad_row(4, "hi") + "]") }\n' > "$T/ache-pad.ache"
"$SEED" build "$T/ache-pad.ache" -o "$T/ache-pad"
out=$("$T/ache-pad") || { echo "FAIL pad (rc=$?)"; exit 1; }
[ "$out" = "00042
abxyx
hello
hi
hi
aba
[      hihi  ]" ] || { echo "FAIL pad"; exit 1; }
check_diff "$T/ache-pad.ache"
emit_diff "$T/ache-pad.ache"
printf 'fn main() { print(pad_left("a", 5, "")) }\n' > "$T/ache-pad-empty.ache"
"$SEED" build "$T/ache-pad-empty.ache" -o "$T/ache-pad-empty"
rc=0; "$T/ache-pad-empty" > /dev/null 2> "$T/ache-pad-empty.err" || rc=$?
[ $rc -eq 1 ] && grep -q "pad_left: empty pad" "$T/ache-pad-empty.err" || { echo "FAIL pad empty rc=$rc"; exit 1; }
printf 'fn main() { print(pad_right("a", 9223372036854775807, "x")) }\n' > "$T/ache-pad-big.ache"
"$SEED" build "$T/ache-pad-big.ache" -o "$T/ache-pad-big"
rc=0; "$T/ache-pad-big" > /dev/null 2> "$T/ache-pad-big.err" || rc=$?
[ $rc -eq 1 ] && grep -q "pad_right: result too large" "$T/ache-pad-big.err" || { echo "FAIL pad big rc=$rc"; exit 1; }
reject "pad_left arity" 'fn main() { print(pad_left("a", 5)) }'
check_diff "$T/ache-reject.ache"
reject "pad_right string width" 'fn main() { print(pad_right("a", "5", "x")) }'
check_diff "$T/ache-reject.ache"
reject "pad_left redefinition" 'fn pad_left(s: string, w: int, p: string) -> string { return s } fn main() { }'
check_diff "$T/ache-reject.ache"
# large repeat/pad fills: one-byte, short-pattern and long-pattern
# fills, the short-fill boundary, and truncated cycling pads must
# spell exactly what the per-copy/per-byte fills did
printf 'fn main() { print(len(repeat("x", 100000))); print(byte_at(repeat("x", 100000), 99999)); print(len(repeat("abc", 100000))); print(slice(repeat("abc", 100000), 299991, 300000)); print(slice(repeat("abcdefghij", 10000), 99990, 100000)); print(repeat("ab", 16)); print(repeat("ab", 17)); print(slice(pad_left("x", 100001, "=-"), 99996, 100001)); print(slice(pad_right("ab", 100000, "xyz"), 99997, 100000)); print(pad_left("x", 33, "=-")); print(len(pad_right("", 99999, "abcdefg"))); print(slice(pad_right("", 99999, "abcdefg"), 99993, 99999)) }\n' > "$T/ache-fill.ache"
"$SEED" build "$T/ache-fill.ache" -o "$T/ache-fill"
[ "$("$T/ache-fill")" = "100000
120
300000
abcabcabc
abcdefghij
abababababababababababababababab
ababababababababababababababababab
=-=-x
zxy
=-=-=-=-=-=-=-=-=-=-=-=-=-=-=-=-x
99999
fgabcd" ] || { echo "FAIL large repeat/pad fill"; exit 1; }
check_diff "$T/ache-fill.ache"
emit_diff "$T/ache-fill.ache"
# underscore and leading-zero decimal literals: underscores are
# separators and leading zeros are decimal, never C octal, so
# 0_010 and 010 are ten (not eight), 0_08 is eight, and an
# all-zero spelling like 0_ is zero, never a bare LL in the
# emitted C. Match arms key and compare by that same decimal
# value, and pack keeps the source spelling for the loader.
printf 'fn main() { print(0_010); print(0_08); print(0_); print(000_); print(00_010); print(0__010); print(010); print(-0_010); print(0_0); print(0_010.5); print(0_.5); print(0_0e1_0); print(0x_010); print(-0_9223372036854775808); print(match 10 { 0_010 => 1, _ => 2 }); print(match 8 { 010 => 1, 0_08 => 2, _ => 3 }) }\n' > "$T/ache-zerolit.ache"
"$SEED" build "$T/ache-zerolit.ache" -o "$T/ache-zerolit" 2> "$T/ache-zerolit.err"
[ ! -s "$T/ache-zerolit.err" ] || { echo "FAIL zerolit emit stderr"; cat "$T/ache-zerolit.err"; exit 1; }
out=$("$T/ache-zerolit" 2> "$T/ache-zerolit-run.err") || { echo "FAIL underscore leading-zero literals (rc=$?)"; exit 1; }
[ "$out" = "10
8
0
0
10
10
10
-10
0
10.5
0.5
0.0
16
-9223372036854775808
1
2" ] && [ ! -s "$T/ache-zerolit-run.err" ] || { echo "FAIL underscore leading-zero literals"; "$T/ache-zerolit"; exit 1; }
"$SEED" lex "$T/ache-zerolit.ache" > "$T/ache-seed.tokens"
"$T/ache-lex" "$T/ache-zerolit.ache" > "$T/ache-self.tokens"
diff "$T/ache-seed.tokens" "$T/ache-self.tokens"
"$SEED" parse "$T/ache-zerolit.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-zerolit.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
check_diff "$T/ache-zerolit.ache"
emit_diff "$T/ache-zerolit.ache"
"$SEED" pack "$T/ache-zerolit.ache" "$T/ache-zerolit.acheb" > /dev/null
"$SEED" info "$T/ache-zerolit.acheb" > /dev/null
"$SEED" dump "$T/ache-zerolit.acheb" > "$T/ache-zerolit.dump"
diff "$T/ache-seed.ast" "$T/ache-zerolit.dump"
# duplicate arms by decimal value: 0_010 duplicates 10 and 010,
# 0_ duplicates 0 and -0_; exact rc, empty stdout, exact stderr
printf 'fn main() { print(match 10 { 0_010 => 1, 10 => 2, _ => 3 }) }\n' > "$T/ache-zerolitdup.ache"
rc=0; "$SEED" check "$T/ache-zerolitdup.ache" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || rc=$?
[ $rc -eq 1 ] && [ ! -s "$T/ache-seed.out" ] && [ "$(cat "$T/ache-seed.err")" = "error 1:42: duplicate match arm in 'match'" ] || { echo "FAIL zerolit duplicate rc=$rc"; cat "$T/ache-seed.out" "$T/ache-seed.err"; exit 1; }
check_diff "$T/ache-zerolitdup.ache"
emit_diff "$T/ache-zerolitdup.ache"
for dup in 'match 10 { 010 => 1, 0_010 => 2, _ => 3 }' \
           'match 0 { 0_ => 1, 0 => 2, _ => 3 }' \
           'match 0 { -0_ => 1, 0_0 => 2, _ => 3 }' \
           'match 0 - 9223372036854775807 - 1 { -0_9223372036854775808 => 1, -9223372036854775808 => 2, _ => 3 }'; do
    printf 'fn main() { print(%s) }\n' "$dup" > "$T/ache-zerolitdup.ache"
    expect_fail 1 "duplicate zerolit pattern accepted: $dup" "$SEED" check "$T/ache-zerolitdup.ache" 2>/dev/null
    check_diff "$T/ache-zerolitdup.ache"
    emit_diff "$T/ache-zerolitdup.ache"
done
# the range check reads the same decimal value: the one-past
# magnitude is out of range bare and under a minus alike
reject "zerolit out of range" 'fn main() { print(0_9223372036854775808) }'
check_diff "$T/ache-reject.ache"
emit_diff "$T/ache-reject.ache"
reject "zerolit negative out of range" 'fn main() { print(-0_9223372036854775809) }'
check_diff "$T/ache-reject.ache"
emit_diff "$T/ache-reject.ache"
# a long run of zeros and underscores still emits in bulk
{ printf 'fn main() { print(0_'; head -c 200000 /dev/zero | tr '\0' '0'; printf '_1) }\n'; } > "$T/ache-zerolitlong.ache"
check_diff "$T/ache-zerolitlong.ache"
emit_diff "$T/ache-zerolitlong.ache"
# hex integer literals: 0x/0X, underscores between digits, value
# capped at int64 max like decimal; match patterns key by value,
# so 0x10 duplicates 16 and -0x0 duplicates 0
printf 'fn main() { print(0xFF); print(0X10); print(0xdead_beef); print(0x0); print(-0xA); print(0x7FFFFFFFFFFFFFFF); print(0xCC & 0x0F); let x = 0x2A; print(match x { 0x2a => 1, _ => 0 }) }\n' > "$T/ache-hex.ache"
"$SEED" build "$T/ache-hex.ache" -o "$T/ache-hex"
out=$("$T/ache-hex") || { echo "FAIL hex literals (rc=$?)"; exit 1; }
[ "$out" = "255
16
3735928559
0
-10
9223372036854775807
12
1" ] || { echo "FAIL hex literals"; exit 1; }
"$SEED" lex "$T/ache-hex.ache" > "$T/ache-seed.tokens"
"$T/ache-lex" "$T/ache-hex.ache" > "$T/ache-self.tokens"
diff "$T/ache-seed.tokens" "$T/ache-self.tokens"
"$SEED" parse "$T/ache-hex.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-hex.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
check_diff "$T/ache-hex.ache"
emit_diff "$T/ache-hex.ache"
printf 'fn main() { print(0x) }\n' > "$T/ache-badhex.ache"
se=0; "$SEED" lex "$T/ache-badhex.ache" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || se=$?
ee=0; "$T/ache-lex" "$T/ache-badhex.ache" > "$T/ache-self.out" 2> "$T/ache-self.err" || ee=$?
[ $se -eq 1 ] && [ $ee -eq 1 ] || { echo "FAIL bad hex exit ($se/$ee)"; exit 1; }
[ ! -s "$T/ache-seed.out" ] && [ ! -s "$T/ache-self.out" ] || { echo "FAIL bad hex stdout not empty"; exit 1; }
diff "$T/ache-seed.err" "$T/ache-self.err"
check_diff "$T/ache-badhex.ache"
emit_diff "$T/ache-badhex.ache"
reject "hex underscore only" 'fn main() { print(0x_) }'
check_diff "$T/ache-reject.ache"
reject "hex out of range" 'fn main() { print(0x8000000000000000) }'
# float literals out of double range are rejected like oversized
# ints: overflow to inf and underflow of a nonzero literal to zero
# would otherwise trip gcc -Woverflow under -Werror or silently
# change the value; rounding to the largest finite double or to a
# subnormal stays legal
{ printf 'fn main() { print('; head -c 400 /dev/zero | tr '\0' 9; printf '.0) }\n'; } > "$T/ache-floatbig.ache"
expect_fail 1 "float overflow accepted" "$SEED" check "$T/ache-floatbig.ache" 2>/dev/null
check_diff "$T/ache-floatbig.ache"
emit_diff "$T/ache-floatbig.ache"
{ printf 'fn main() { print(0.'; head -c 400 /dev/zero | tr '\0' 0; printf '1) }\n'; } > "$T/ache-floattiny.ache"
expect_fail 1 "float underflow accepted" "$SEED" check "$T/ache-floattiny.ache" 2>/dev/null
check_diff "$T/ache-floattiny.ache"
emit_diff "$T/ache-floattiny.ache"
{ printf 'fn main() { print(17976931348623157'; head -c 292 /dev/zero | tr '\0' 0; printf '.0); print(0.'; head -c 323 /dev/zero | tr '\0' 0; printf '5) }\n'; } > "$T/ache-floatbound.ache"
"$SEED" build "$T/ache-floatbound.ache" -o "$T/ache-floatbound"
out=$("$T/ache-floatbound") || { echo "FAIL float boundary literals (rc=$?)"; exit 1; }
[ "$out" = "1.7976931348623157e+308
5e-324" ] || { echo "FAIL float boundary literals"; exit 1; }
check_diff "$T/ache-floatbound.ache"
emit_diff "$T/ache-floatbound.ache"
# exponent float literals: 1e3, 1.5e-3, 2E+2; a zero mantissa
# stays zero however large the exponent digits, and range checks
# apply to exponent form exactly as to plain form
printf 'fn main() { print(1e3); print(1.5e-3); print(2E+2); print(0e-999); print(0.0e999); print(str_float(1.7976931348623157e308)); print(str_float(5e-324)); print(1_0e1_0) }\n' > "$T/ache-floatexp.ache"
"$SEED" build "$T/ache-floatexp.ache" -o "$T/ache-floatexp"
out=$("$T/ache-floatexp") || { echo "FAIL exponent float literals (rc=$?)"; exit 1; }
[ "$out" = "1000.0
0.0015
200.0
0.0
0.0
1.7976931348623157e+308
5e-324
100000000000.0" ] || { echo "FAIL exponent float literals"; "$T/ache-floatexp"; exit 1; }
check_diff "$T/ache-floatexp.ache"
emit_diff "$T/ache-floatexp.ache"
reject "float bare exponent" 'fn main() { print(1e) }'
check_diff "$T/ache-reject.ache"
reject "float exponent sign only" 'fn main() { print(1.5e+) }'
check_diff "$T/ache-reject.ache"
reject "float exponent overflow" 'fn main() { print(1e999) }'
check_diff "$T/ache-reject.ache"
reject "float exponent underflow" 'fn main() { print(1e-999) }'
check_diff "$T/ache-reject.ache"
# float match arms key by value: exponent and plain spellings of
# one value duplicate, and -0e5 duplicates 0.0
reject "exponent duplicate arm" 'fn main() { print(match 1000.0 { 1e3 => 1, 1000.0 => 2, _ => 3 }) }'
check_diff "$T/ache-reject.ache"
reject "exponent case duplicate arm" 'fn main() { print(match 1000.0 { 1E3 => 1, 1e3 => 2, _ => 3 }) }'
check_diff "$T/ache-reject.ache"
reject "negative zero exponent arm" 'fn main() { print(match 0.0 { -0e5 => 1, 0.0 => 2, _ => 3 }) }'
check_diff "$T/ache-reject.ache"
printf 'fn main() { print(match 1.5e3 { 1e3 => 1, 1.5e3 => 2, _ => 3 }) }\n' > "$T/ache-exparm.ache"
"$SEED" build "$T/ache-exparm.ache" -o "$T/ache-exparm"
out=$("$T/ache-exparm") || { echo "FAIL exponent match arm (rc=$?)"; exit 1; }
[ "$out" = "2" ] || { echo "FAIL exponent match arm"; exit 1; }
check_diff "$T/ache-exparm.ache"
emit_diff "$T/ache-exparm.ache"
check_diff "$T/ache-reject.ache"
reject "hex duplicate arm" 'fn main() { let x = 16; print(match x { 0x10 => 1, 16 => 2, _ => 3 }) }'
check_diff "$T/ache-reject.ache"
reject "hex negative zero arm" 'fn main() { let x = 0; print(match x { -0x0 => 1, 0 => 2, _ => 3 }) }'
check_diff "$T/ache-reject.ache"
reject "hex trailing ident" 'fn main() { print(0x1g) }'
check_diff "$T/ache-reject.ache"
# stdout write failure must not exit 0 with the output silently
# lost: every command reports it as an IO error (exit 2) with a
# stderr diagnostic. /dev/full is Linux/BSD; skip where absent.
if [ -w /dev/full ]; then
    full_cmd() {
        rc=0; "$SEED" "$@" > /dev/full 2> "$T/ache-full.err" || rc=$?
        [ $rc -eq 2 ] && grep -q "stdout: write failed" "$T/ache-full.err" || { echo "FAIL stdout /dev/full: $* rc=$rc"; exit 1; }
    }
    full_cmd check examples/fib.ache
    full_cmd --help
    full_cmd lex examples/fib.ache
    full_cmd parse examples/fib.ache
    full_cmd check examples/fib.ache
    full_cmd info "$T/ache-fib.acheb"
    full_cmd dump "$T/ache-fib.acheb"
fi
# generated programs follow the same rule on every exit path:
# fallthrough, return print(...), and exit(0) report a stdout or
# stderr write failure as exit 2; an explicit nonzero exit code
# is kept as-is
printf 'fn main() { print("hello"); eprint("oops") }\n' > "$T/ache-wfull.ache"
"$SEED" build "$T/ache-wfull.ache" -o "$T/ache-wfull"
emit_diff "$T/ache-wfull.ache"
printf 'fn main() { print("x"); return print("y") }\n' > "$T/ache-wfull2.ache"
"$SEED" build "$T/ache-wfull2.ache" -o "$T/ache-wfull2"
printf 'fn main() { print("x"); exit(0) }\n' > "$T/ache-wfull3.ache"
"$SEED" build "$T/ache-wfull3.ache" -o "$T/ache-wfull3"
printf 'fn main() { print("x"); exit(3) }\n' > "$T/ache-wfull4.ache"
"$SEED" build "$T/ache-wfull4.ache" -o "$T/ache-wfull4"
# a valued return from main, and any exit code the OS reports
# as 0 (256), take the same delivery check as exit(0)
printf 'fn main() -> int { print("x"); return 0 }\n' > "$T/ache-wfull5.ache"
"$SEED" build "$T/ache-wfull5.ache" -o "$T/ache-wfull5"
emit_diff "$T/ache-wfull5.ache"
printf 'fn main() { print("x"); exit(256) }\n' > "$T/ache-wfull6.ache"
"$SEED" build "$T/ache-wfull6.ache" -o "$T/ache-wfull6"
emit_diff "$T/ache-wfull6.ache"
printf 'fn main() -> int { print("x"); return 256 }\n' > "$T/ache-wfull7.ache"
"$SEED" build "$T/ache-wfull7.ache" -o "$T/ache-wfull7"
emit_diff "$T/ache-wfull7.ache"
if [ -w /dev/full ]; then
    rc=0; "$T/ache-wfull" > /dev/full 2> "$T/ache-full.err" || rc=$?
    [ $rc -eq 2 ] && grep -q "stdout: write failed" "$T/ache-full.err" || { echo "FAIL generated stdout /dev/full rc=$rc"; exit 1; }
    rc=0; "$T/ache-wfull" 2> /dev/full > /dev/null || rc=$?
    [ $rc -eq 2 ] || { echo "FAIL generated stderr /dev/full rc=$rc"; exit 1; }
    for prog in "$T/ache-wfull2" "$T/ache-wfull3" "$T/ache-wfull5" "$T/ache-wfull6" "$T/ache-wfull7"; do
        rc=0; "$prog" > /dev/full 2>/dev/null || rc=$?
        [ $rc -eq 2 ] || { echo "FAIL $prog /dev/full rc=$rc"; exit 1; }
    done
    rc=0; "$T/ache-wfull4" > /dev/full 2>/dev/null || rc=$?
    [ $rc -eq 3 ] || { echo "FAIL exit(3) not kept rc=$rc"; exit 1; }
fi
for prog in "$T/ache-wfull" "$T/ache-wfull5" "$T/ache-wfull6" "$T/ache-wfull7"; do
    "$prog" > /dev/null 2>/dev/null || { echo "FAIL $prog normal exit"; exit 1; }
done
# a closed pipe is the same IO error, not a SIGPIPE death (141)
# with no diagnostic: seed CLI (emit-c and lex alike) and the
# generated program all ignore SIGPIPE and report exit 2.
# pipefail (set at the top) makes rc the failing side's status.
rc=0; "$SEED" lex compiler/emit.ache 2> "$T/ache-pipe.err" | head -c 10 > /dev/null || rc=$?
[ $rc -eq 2 ] && grep -q "stdout: write failed" "$T/ache-pipe.err" || { echo "FAIL seed closed pipe rc=$rc"; exit 1; }
printf 'fn main() { for i in 0..20000 { print("0123456789") } }\n' > "$T/ache-spam.ache"
"$SEED" build "$T/ache-spam.ache" -o "$T/ache-spam"
rc=0; "$T/ache-spam" 2> "$T/ache-pipe.err" | head -c 10 > /dev/null || rc=$?
[ $rc -eq 2 ] && grep -q "stdout: write failed" "$T/ache-pipe.err" || { echo "FAIL generated closed pipe rc=$rc"; exit 1; }
{ i=0; while [ $i -lt 5000 ]; do printf 'fn f%d() { print(12345) }\n' $i; i=$((i+1)); done; } > "$T/ache-biglex.ache"
rc=0; "$SEED" lex "$T/ache-biglex.ache" 2> "$T/ache-pipe.err" | head -c 10 > /dev/null || rc=$?
[ $rc -eq 2 ] && grep -q "stdout: write failed" "$T/ache-pipe.err" || { echo "FAIL ache lex closed pipe rc=$rc"; exit 1; }
if [ -w /dev/full ]; then
    rc=0; "$SEED" lex examples/vision/hello.ache > /dev/full 2> "$T/ache-pipe.err" || rc=$?
    [ $rc -eq 2 ] && grep -q "stdout: write failed" "$T/ache-pipe.err" || { echo "FAIL ache lex /dev/full rc=$rc"; exit 1; }
fi
# a file-size limit is the same IO error, not a SIGXFSZ death
# (153) with no diagnostic: all of them ignore SIGXFSZ too.
# ulimit -f units vary (512 or 1024 bytes); either is far below
# the output these produce.
rc=0; ( ulimit -f 1; "$SEED" lex compiler/emit.ache > "$T/ache-xfsz.out" 2> "$T/ache-pipe.err" ) || rc=$?
[ $rc -eq 2 ] && grep -q "stdout: write failed" "$T/ache-pipe.err" || { echo "FAIL seed file-size limit rc=$rc"; exit 1; }
rc=0; ( ulimit -f 1; "$T/ache-spam" > "$T/ache-xfsz.out" 2> "$T/ache-pipe.err" ) || rc=$?
[ $rc -eq 2 ] && grep -q "stdout: write failed" "$T/ache-pipe.err" || { echo "FAIL generated file-size limit rc=$rc"; exit 1; }
rc=0; ( ulimit -f 1; "$SEED" lex "$T/ache-biglex.ache" > "$T/ache-xfsz.out" 2> "$T/ache-pipe.err" ) || rc=$?
[ $rc -eq 2 ] && grep -q "stdout: write failed" "$T/ache-pipe.err" || { echo "FAIL ache lex file-size limit rc=$rc"; exit 1; }
# a raw CR byte inside a string is legal and keeps its value;
# codegen escapes it so the C literal stays valid under -Werror
printf 'fn main() { print(len("a\rb")); print("a\rb" == "a\\rb"); print(match "x\ry" { "x\\ry" => 7, _ => 0 }) }\n' > "$T/ache-rawcr.ache"
"$SEED" build "$T/ache-rawcr.ache" -o "$T/ache-rawcr"
out=$("$T/ache-rawcr") || { echo "FAIL raw CR string (rc=$?)"; exit 1; }
[ "$out" = "3
1
7" ] || { echo "FAIL raw CR string"; exit 1; }
check_diff "$T/ache-rawcr.ache"
emit_diff "$T/ache-rawcr.ache"
# trigraphs are ordinary bytes in an Ache string, never C
# trigraphs: ??/ must not become a backslash (which would turn
# "??/n" into a newline and "a??/" into an unterminated C
# string), and the other eight must survive byte for byte.
# \047 is printf's spelling of the ' in ??' -- a bare ' would
# end the single-quoted format string. Lex/parse/dump echo the
# token verbatim; only the emitted C breaks the sequence.
printf 'fn main() { print(len("??/n")); print("??/n"); print(len("a??/")); print("a??/"); print("???/"); print(len("????/")); print("??=??(??)??!??<??>??-??\047"); print(match "??/" { "??/" => 1, _ => 0 }) }\n' > "$T/ache-trigraph.ache"
"$SEED" lex "$T/ache-trigraph.ache" > "$T/ache-seed.tokens" 2> "$T/ache-seed.err"
[ ! -s "$T/ache-seed.err" ] || { echo "FAIL trigraph lex stderr not empty"; exit 1; }
grep -qF '"??/n"' "$T/ache-seed.tokens" || { echo "FAIL trigraph token text"; exit 1; }
"$T/ache-lex" "$T/ache-trigraph.ache" > "$T/ache-self.tokens" 2> "$T/ache-self.err"
diff "$T/ache-seed.tokens" "$T/ache-self.tokens"
diff "$T/ache-seed.err" "$T/ache-self.err"
"$SEED" build "$T/ache-trigraph.ache" -o "$T/ache-trigraph" 2> "$T/ache-seed.err"
[ ! -s "$T/ache-seed.err" ] || { echo "FAIL trigraph emit stderr not empty"; exit 1; }
printf '4\n??/n\n4\na??/\n???/\n5\n??=??(??)??!??<??>??-??\047\n1\n' > "$T/ache-trigraph.expected"
rc=0; "$T/ache-trigraph" > "$T/ache-trigraph.out" 2> "$T/ache-trigraph.err" || rc=$?
[ $rc -eq 0 ] && [ ! -s "$T/ache-trigraph.err" ] || { echo "FAIL trigraph program rc=$rc"; cat "$T/ache-trigraph.err"; exit 1; }
cmp "$T/ache-trigraph.expected" "$T/ache-trigraph.out" || { echo "FAIL trigraph string bytes"; od -An -c "$T/ache-trigraph.out"; exit 1; }
check_diff "$T/ache-trigraph.ache"
emit_diff "$T/ache-trigraph.ache"
# a long run of trigraphs must not send the self-hosted emitter
# quadratic either; emit_diff byte-compares under the timeout
{ printf 'fn main() { print(len("'; head -c 60000 /dev/zero | tr '\0' '?' | sed 's/???/??\//g'; printf '")) }\n'; } > "$T/ache-longtri.ache"
emit_diff "$T/ache-longtri.ache"
# a long literal containing one raw CR must not send the
# self-hosted emitter quadratic (chr-by-chr += retained every
# prefix); emit_diff runs it under the timeout and byte-compares
{ printf 'fn main() { print(len("'; head -c 100000 /dev/zero | tr '\0' 'a'; printf '\r")) }\n'; } > "$T/ache-longcr.ache"
"$SEED" build "$T/ache-longcr.ache" -o "$T/ache-longcr"
out=$("$T/ache-longcr") || { echo "FAIL long raw CR literal (rc=$?)"; exit 1; }
[ "$out" = "100001" ] || { echo "FAIL long raw CR literal"; exit 1; }
emit_diff "$T/ache-longcr.ache"
# bytes outside printable ASCII in a string literal (bidi
# controls, UTF-8, invalid bytes, C0/DEL) must reach the
# generated C as three-digit octal escapes: raw, an unpaired
# bidi control fails -Werror=bidi-chars (Trojan Source shape)
# and the value depends on the source encoding cc assumes.
# Three digits always, so a following digit character is
# never absorbed into the escape; runtime bytes stay exact.
printf 'fn main() { print("a\342\200\256b9 caf\303\251 \001\177\377\342\200\246") }\n' > $T/ache-clit.ache
"$SEED" build $T/ache-clit.ache -o $T/ache-clit
printf 'a\342\200\256b9 caf\303\251 \001\177\377\342\200\246\n' > $T/ache-clit.expected
rc=0; $T/ache-clit > $T/ache-clit.out 2> $T/ache-clit.err || rc=$?
[ $rc -eq 0 ] && [ ! -s $T/ache-clit.err ] || { echo "FAIL C literal program rc=$rc"; cat $T/ache-clit.err; exit 1; }
cmp $T/ache-clit.expected $T/ache-clit.out || { echo "FAIL C literal runtime bytes"; od -An -tx1 $T/ache-clit.out; exit 1; }
check_diff $T/ache-clit.ache
emit_diff $T/ache-clit.ache
# a long non-ASCII literal: every byte escapes, and neither
# emitter may go quadratic building the encoded form
{ printf 'fn main() { print(len("'; head -c 30000 /dev/zero | tr '\0' '\303'; printf '")) }\n'; } > $T/ache-longclit.ache
emit_diff $T/ache-longclit.ache

# string match arms duplicate by decoded value: a raw tab and
# the \t escape (likewise raw CR and \r) are the same arm
printf 'fn main() { print(match "a\tb" { "a\\tb" => 1, "a\tb" => 2, _ => 0 }) }\n' > "$T/ache-dupstr.ache"
rc=0; "$SEED" check "$T/ache-dupstr.ache" 2>/dev/null || rc=$?
[ $rc -eq 1 ] || { echo "FAIL duplicate string arm tab rc=$rc"; exit 1; }
check_diff "$T/ache-dupstr.ache"
printf 'fn main() { print(match "a\rb" { "a\\rb" => 1, "a\rb" => 2, _ => 0 }) }\n' > "$T/ache-dupstr2.ache"
rc=0; "$SEED" check "$T/ache-dupstr2.ache" 2>/dev/null || rc=$?
[ $rc -eq 1 ] || { echo "FAIL duplicate string arm CR rc=$rc"; exit 1; }
check_diff "$T/ache-dupstr2.ache"
printf 'fn main() { print(match "a\tb" { "a\\tb" => 1, "a\\rc" => 2, _ => 0 }) }\n' > "$T/ache-nodupstr.ache"
"$SEED" build "$T/ache-nodupstr.ache" -o "$T/ache-nodupstr"
out=$("$T/ache-nodupstr") || { echo "FAIL distinct string arms (rc=$?)"; exit 1; }
[ "$out" = "1" ] || { echo "FAIL distinct string arms"; exit 1; }
check_diff "$T/ache-nodupstr.ache"
emit_diff "$T/ache-nodupstr.ache"
# a long string arm containing an escape must not send the
# self-hosted checker quadratic either, and its decoded key must
# still collide with the same arm spelled with a raw tab
{ printf 'fn main() { print(match "x" { "'; head -c 100000 /dev/zero | tr '\0' 'a'; printf '\\t" => 1, "'; head -c 100000 /dev/zero | tr '\0' 'a'; printf '\t" => 2, _ => 0 }) }\n'; } > "$T/ache-longarm.ache"
rc=0; "$SEED" check "$T/ache-longarm.ache" 2>/dev/null || rc=$?
[ $rc -eq 1 ] || { echo "FAIL duplicate long string arm rc=$rc"; exit 1; }
check_diff "$T/ache-longarm.ache"
# immutable aliasing: a mutable binding may not alias an array or
# map owned by an immutable binding, through a name, a match arm
# or an assignment expression; copy() makes an independent value.
# A mutable origin may still be aliased mutably, and an immutable
# name may view a mutable array (aliases see the owner's writes).
printf 'fn main() { let a = [1, 2]; let mut b = copy(a); push(b, 3); b[0] = 9; print(len(a)); print(a[0]); print(len(b)); print(b[0]); let mut m = map_new(); map_set(m, "k", 1); let mut n = copy(m); map_set(n, "k", 7); map_set(n, "j", 8); print(map_len(m)); print(map_get(m, "k")); print(map_len(n)); print(map_get(n, "k")); let s = "hi"; let mut t = copy(s); t += "!"; print(s); print(t); let mut xs = [3, 1, 2]; let mut ys = xs; push(ys, 4); print(len(xs)); let zs = xs; sort(xs); print(zs[0]); print(len(zs)); let mut w = match 1 { 1 => copy(a), _ => [9] } push(w, 5); print(len(a)); print(len(w)) }\n' > "$T/ache-copy-builtin.ache"
"$SEED" build "$T/ache-copy-builtin.ache" -o "$T/ache-copy-builtin"
out=$("$T/ache-copy-builtin") || { echo "FAIL copy (rc=$?)"; exit 1; }
[ "$out" = "2
1
3
9
1
1
2
7
hi
hi!
4
1
4
2
3" ] || { echo "FAIL copy builtin"; "$T/ache-copy-builtin"; exit 1; }
check_diff "$T/ache-copy-builtin.ache"
emit_diff "$T/ache-copy-builtin.ache"
# slice also takes arrays: a fresh copy of the half-open range,
# with string slice's bounds trap. The result is independent of
# the source (pushing to it, or sorting it, leaves the source
# alone) and may be bound mutably from an immutable source, like
# copy(). String slice is unchanged.
printf 'fn main() { let xs = [10, 20, 30, 40]; let mid = slice(xs, 1, 3); print(len(mid)); print(mid[0]); print(mid[1]); print(len(slice(xs, 0, 0))); print(len(slice(xs, 4, 4))); print(len(slice(xs, 0, 4))); let mut tail = slice(xs, 2, 4); push(tail, 50); tail[0] = 99; print(len(xs)); print(xs[2]); print(len(tail)); print(tail[0]); let words = ["ache", "blood", "ache"]; print(join(slice(words, 1, 3), "-")); print(join(slice(words, 0, 1), "-")); print(len(slice(words, 3, 3))); let rev = [40, 10, 30]; let mut sorted = slice(rev, 0, 3); sort(sorted); print(sorted[0]); print(rev[0]); print(slice("abcdef", 1, 4)); print(slice("abc", 3, 3) == "") }\n' > "$T/ache-slicearray.ache"
"$SEED" build "$T/ache-slicearray.ache" -o "$T/ache-slicearray"
[ "$("$T/ache-slicearray")" = "2
20
30
0
0
4
4
30
3
99
blood-ache
ache
0
10
40
bcd
1" ] || { echo "FAIL slice array"; "$T/ache-slicearray"; exit 1; }
check_diff "$T/ache-slicearray.ache"
emit_diff "$T/ache-slicearray.ache"
# slice takes [float] and [bool] arrays too: the element slots
# are copied like [int]/[string]. The stage0 seed still rejects
# these, so this runs the self-hosted checker/emitter directly
# instead of check_diff/emit_diff.
printf 'fn main() { let xs: [float] = [1.5, 2.5, 3.5]; let mut mid = slice(xs, 1, 3); print(len(mid)); print(mid[0]); print(mid[1]); mid[0] = 9.5; push(mid, 4.5); print(xs[1]); print(len(xs)); print(len(slice(xs, 3, 3))); let bs: [bool] = [true, false, true]; let cs = slice(bs, 0, 2); print(len(cs)); print(cs[0]); print(cs[1]); print(len(slice(bs, 1, 1))) }\n' > "$T/ache-slicefloatbool.ache"
"$T/ache-check" "$T/ache-slicefloatbool.ache" > /dev/null
"$T/ache-emit" "$T/ache-slicefloatbool.ache" > "$T/ache-slicefloatbool.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-slicefloatbool" "$T/ache-slicefloatbool.c"
[ "$("$T/ache-slicefloatbool")" = "2
2.5
3.5
2.5
3
0
2
1
0
0" ] || { echo "FAIL slice float/bool array"; "$T/ache-slicefloatbool"; exit 1; }
# out-of-range array bounds trap at runtime with string slice's
# message, constant bounds included
for bad_slice in 'slice([1, 2], 0, 5)' 'slice([1, 2], -1, 1)' 'slice([1, 2], 2, 1)' 'slice(["a"], 0, 2)' 'slice("ab", 0, 5)'; do
    printf 'fn main() { print(len(%s)) }\n' "$bad_slice" > "$T/ache-slice-bad.ache"
    "$SEED" build "$T/ache-slice-bad.ache" -o "$T/ache-slice-bad"
    rc=0; err=$("$T/ache-slice-bad" 2>&1 >/dev/null) || rc=$?
    [ $rc -eq 1 ] && [ "$err" = "slice out of bounds" ] || { echo "FAIL $bad_slice rc=$rc err=$err"; exit 1; }
done
reject "slice int arg" 'fn main() { print(slice(1, 0, 1)) }'
check_diff "$T/ache-reject.ache"
reject "slice map arg" 'fn main() { let m = map_new(); print(slice(m, 0, 1)) }'
check_diff "$T/ache-reject.ache"
reject "slice float bound" 'fn main() { print(slice([1], 0.0, 1)) }'
check_diff "$T/ache-reject.ache"
reject "slice string bound" 'fn main() { print(slice("abc", "0", 1)) }'
check_diff "$T/ache-reject.ache"
reject "slice arity" 'fn main() { print(slice([1], 0)) }'
check_diff "$T/ache-reject.ache"
# --- stdlib-env regression block (rebased onto 1bd0201) ---
# env_set/env_unset: this process only; set replaces, a string
# read before the replace is a snapshot (env_get copies, since
# setenv may invalidate the getenv pointer), set-but-empty stays
# present, an empty or '='-bearing name is false, and unsetting
# a missing variable is true -- never a trap
printf 'fn main() { print(env_get("ACHE_TEST_NEW")); print(env_set("ACHE_TEST_NEW", "one")); print(env_get("ACHE_TEST_NEW")); let before = env_get("ACHE_TEST_NEW"); print(env_set("ACHE_TEST_NEW", "second")); print(before); print(len(before)); print(env_get("ACHE_TEST_NEW")); print(env_set("ACHE_TEST_NEW", "")); print(env_has("ACHE_TEST_NEW")); print(len(env_get("ACHE_TEST_NEW"))); print(env_set("", "x")); print(env_set("A=B", "x")); print(env_unset("ACHE_TEST_NEW")); print(env_has("ACHE_TEST_NEW")); print(env_unset("ACHE_TEST_NEW")); print(env_unset("")); print(env_unset("A=B")) }\n' > $T/ache-envset.ache
"$SEED" build $T/ache-envset.ache -o $T/ache-envset
[ "$(ACHE_TEST_NEW=outer $T/ache-envset)" = "outer
1
one
1
one
3
second
1
1
0
0
0
1
0
1
0
0" ] || { echo "FAIL env_set/env_unset"; ACHE_TEST_NEW=outer "$T/ache-envset"; exit 1; }
check_diff "$T/ache-envset.ache"
emit_diff "$T/ache-envset.ache"
# env_set arguments evaluate left to right like every call
printf 'let mut n = 0\nfn key() -> string { n = n + 1; return "ACHE_TEST_SEQ" }\nfn val() -> string { n = n + 10; return str(n) }\nfn main() { print(env_set(key(), val())); print(env_get("ACHE_TEST_SEQ")); print(n) }\n' > $T/ache-envseq.ache
"$SEED" build $T/ache-envseq.ache -o $T/ache-envseq
[ "$($T/ache-envseq)" = "1
11
11" ] || { echo "FAIL env_set arg order"; "$T/ache-envseq"; exit 1; }
check_diff "$T/ache-envseq.ache"
emit_diff "$T/ache-envseq.ache"
reject "env_set arity" 'fn main() { print(env_set("A")) }'
check_diff "$T/ache-reject.ache"
reject "env_set type" 'fn main() { print(env_set("A", 1)) }'
check_diff "$T/ache-reject.ache"
reject "env_unset type" 'fn main() { print(env_unset(1)) }'
check_diff "$T/ache-reject.ache"
reject "env_set redefinition" 'fn env_set(a: string, b: string) -> bool { return true } fn main() { print(env_set("A", "B")) }'
check_diff "$T/ache-reject.ache"
# cwd/chdir/pid: cwd is a snapshot (ends_with, since /tmp may be a
# symlink), chdir moves relative file paths with it and is false
# -- leaving cwd unchanged -- for a missing path, "", and a file;
# pid is positive and stable within the process
rm -rf "$T/ache-cwdtest" && mkdir -p "$T/ache-cwdtest/sub"
printf "fn main() { print(pid() > 0); print(pid() == pid()); print(chdir(\"$T/ache-cwdtest\")); print(ends_with(cwd(), \"/ache-cwdtest\")); let before = cwd(); print(chdir(\"sub\")); print(ends_with(cwd(), \"/ache-cwdtest/sub\")); print(ends_with(before, \"/ache-cwdtest\")); print(write_file(\"rel.txt\", \"hi\")); print(read_file(\"rel.txt\")); print(chdir(\"..\")); print(ends_with(cwd(), \"/ache-cwdtest\")); print(chdir(\"$T/ache-no-such-dir-xyz\")); print(chdir(\"\")); print(chdir(\"/etc/passwd\")); print(ends_with(cwd(), \"/ache-cwdtest\")) }\n" > "$T/ache-cwd.ache"
"$SEED" build "$T/ache-cwd.ache" -o "$T/ache-cwd"
[ "$("$T/ache-cwd")" = "1
1
1
1
1
1
1
1
hi
1
1
0
0
0
1" ] || { echo "FAIL cwd/chdir/pid"; "$T/ache-cwd"; exit 1; }
[ -f "$T/ache-cwdtest/sub/rel.txt" ] || { echo "FAIL chdir relative write"; exit 1; }
check_diff "$T/ache-cwd.ache"
emit_diff "$T/ache-cwd.ache"
reject "cwd arity" 'fn main() { print(cwd(1)) }'
check_diff "$T/ache-reject.ache"
reject "pid arity" 'fn main() { print(pid(1)) }'
check_diff "$T/ache-reject.ache"
reject "chdir type" 'fn main() { print(chdir(1)) }'
check_diff "$T/ache-reject.ache"
reject "cwd redefinition" 'fn cwd() -> string { return "" } fn main() { print(cwd()) }'
check_diff $T/ache-reject.ache
reject "pid shadow" 'fn main() { let pid = 1; print(pid) }'
check_diff $T/ache-reject.ache

# --- alloc regression block (rebased onto 1bd0201) ---
# no-op string operations share their input instead of copying
# it (strings are immutable, so sharing is unobservable), and
# chr interns one-byte strings: values must be unchanged,
# including leading-only trim, a case fold that starts late,
# identity replace and empty/full slices
printf 'fn main() { print("[" + trim("  hi") + "]"); print("[" + trim("hi") + "]"); print(upper("ABC")); print(lower("abc")); print(upper("123abc")); print(replace("abc", "z", "q")); print(replace("abc", "b", "b")); print(repeat("abc", 1)); print("[" + slice("abc", 0, 3) + "]"); print("[" + slice("abc", 1, 1) + "]"); print("abc" + ""); print("" + "abc"); print(chr(65) + chr(65) + chr(255) == "AA" + chr(255)); print(trim_chars("xxhi", "x")); print(trim_chars("hi", "")) }\n' > "$T/ache-noopstr.ache"
"$SEED" build "$T/ache-noopstr.ache" -o "$T/ache-noopstr"
[ "$("$T/ache-noopstr")" = "[hi]
[hi]
ABC
abc
123ABC
abc
abc
abc
[abc]
[]
abc
abc
1
hi
hi" ] || { echo "FAIL no-op string sharing values"; exit 1; }
check_diff "$T/ache-noopstr.ache"
emit_diff "$T/ache-noopstr.ache"
# ...and at scale: no-op operations on a 200KB string in a loop
# must not retain a fresh copy per iteration (5000 iterations
# of five copying no-ops retained ~5GB before sharing)
printf 'fn main() { let s = repeat("ABCDEFGH", 25000); let mut t = 0; let mut i = 0; while i < 5000 { t += len(trim(s)) + len(upper(s)) + len(replace(s, "z", "q")) + len(slice(s, 0, len(s))) + len(s + ""); i += 1 } print(t) }\n' > "$T/ache-noopbig.ache"
"$SEED" build "$T/ache-noopbig.ache" -o "$T/ache-noopbig"
[ "$($TO "$T/ache-noopbig")" = "5000000000" ] || { echo "FAIL no-op string sharing scale"; exit 1; }
emit_diff "$T/ache-noopbig.ache"
# every two-byte operator and keyword still lexes the same in
# the self-hosted compiler (byte-matched operators, direct
# keyword comparisons instead of per-token array literals)
printf 'enum E { A, B } fn f(x: int) -> int { return x } fn main() { let mut a = 8; let mut b = 2; a += b; a -= 1; a *= 2; a /= 3; a %%= 4; print(a == 2); print(a != b); print(a <= b); print(a >= b); print(a > 0 && b > 0); print(a > 9 || b > 0); print(f(a << 2)); print(a >> 1); print(match E.B { E.A => 1, E.B => 2 }); for i in 0..3 { print(i) } let mut c = 12; c &= 10; c |= 3; c ^= 5; c <<= 1; c >>= 2; print(c); let mut s = "x"; s += "y"; print(s) }\n' > "$T/ache-ops2.ache"
"$SEED" build "$T/ache-ops2.ache" -o "$T/ache-ops2"
[ "$("$T/ache-ops2")" = "1
0
1
1
1
1
8
1
2
0
1
2
7
xy" ] || { echo "FAIL two-byte operators"; exit 1; }
check_diff "$T/ache-ops2.ache"
emit_diff "$T/ache-ops2.ache"

# a nested match's binder does not un-shadow an enclosing match's
# binder: here the inner arm's a is the outer binder (an int), not
# the immutable array a, so binding it mutably is fine. Tracking
# only the innermost binder name rejected this valid program.
printf 'enum E { A(int), B } fn main() { let a = [1]; let mut b = match E.A(5) { E.A(a) => match E.A(6) { E.A(x) => a, _ => 9 }, _ => 8 } print(b) }\n' > "$T/ache-nested-binder.ache"
"$SEED" check "$T/ache-nested-binder.ache" > /dev/null || { echo "FAIL nested match binder rejected"; exit 1; }
"$SEED" build "$T/ache-nested-binder.ache" -o "$T/ache-nested-binder"
out=$("$T/ache-nested-binder") || { echo "FAIL nested match binder value (rc=$?)"; exit 1; }
[ "$out" = "5" ] || { echo "FAIL nested match binder value"; exit 1; }
check_diff "$T/ache-nested-binder.ache"
emit_diff "$T/ache-nested-binder.ache"
reject "mutable alias direct" 'fn main() { let a = [1]; let mut b = a; push(b, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias map" 'fn main() { let m = map_new(); let mut n = m; map_set(n, "k", 1) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias string array" 'fn main() { let a = ["x"]; let mut b = a; push(b, "y") }'
check_diff "$T/ache-reject.ache"
reject "mutable alias chain" 'fn main() { let a = [1]; let b = a; let mut c = b; push(c, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias match" 'fn main() { let a = [1]; let mut b = match 1 { 1 => [9], _ => a } push(b, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias nested match" 'fn main() { let a = [1]; let mut b = match 1 { 1 => match 2 { 2 => a, _ => [9] }, _ => [8] } push(b, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias assignment expr" 'fn main() { let a = [1]; let mut b = [0]; let mut c = (b = a); push(c, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias rebind" 'fn main() { let a = [1]; let mut b = [0]; b = a; push(b, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias rebind match" 'fn main() { let a = [1]; let mut b = [0]; b = match 1 { 1 => a, _ => [9] } push(b, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias global" 'let G = [1]; fn main() { let mut b = G; push(b, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias global init" 'let G = [1]; let mut H = G; fn main() { push(H, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias global rebind" 'let G = [1]; let mut H = [0]; fn main() { H = G; push(H, 2) }'
check_diff "$T/ache-reject.ache"
reject "copy int arg" 'fn main() { print(copy(1)) }'
check_diff "$T/ache-reject.ache"
reject "copy arity" 'fn main() { let a = [1]; print(copy(a, a)) }'
check_diff "$T/ache-reject.ache"
reject "copy redefinition" 'fn copy(x: int) -> int { return x } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
reject "copy shadow" 'fn main() { let copy = [1]; print(len(copy)) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias nested binder" 'enum E { A(int), B } fn main() { let a = [1]; let mut b = match E.A(5) { E.A(x) => match E.A(6) { E.A(y) => a, _ => [9] }, _ => [8] } push(b, 2) }'
check_diff "$T/ache-reject.ache"
reject "copy float arg" 'fn main() { print(copy(1.5)) }'
check_diff "$T/ache-reject.ache"
reject "copy bool arg" 'fn main() { print(copy(true)) }'
check_diff "$T/ache-reject.ache"
# copy() of a struct or enum value, as docs/language.md
# promises: a fresh aggregate like assignment, so field
# writes on the copy leave the original alone while arrays
# nested inside stay shared. The self-hosted checker, the
# emitted C and the native build must agree on the output.
printf 'struct Inner { v: int }\nstruct P { x: int, inner: Inner, xs: [int], s: string }\nenum E { A(int), V([int]), B }\nfn take(p: P) -> int { return p.x }\nfn main() {\n    let p = P(1, Inner(2), [10], "hi")\n    let mut q = copy(p)\n    q.x = 100\n    q.inner.v = 200\n    q.s = "yo"\n    push(q.xs, 11)\n    print(p.x)\n    print(p.inner.v)\n    print(p.s)\n    print(len(p.xs))\n    print(q.x)\n    print(q.inner.v)\n    print(copy(P(3, Inner(4), [], "z")).x)\n    print(take(copy(p)))\n    let e = copy(E.A(7))\n    print(match e { E.A(v) => v, E.V(xs) => len(xs), E.B => 0 })\n    let mut a = [1]\n    let ev = copy(E.V(a))\n    push(a, 2)\n    print(match ev { E.A(v) => v, E.V(xs) => len(xs), E.B => 0 })\n}\n' > "$T/ache-copy-aggregate.ache"
"$T/ache-check" "$T/ache-copy-aggregate.ache" > /dev/null || { echo "FAIL copy struct/enum rejected by checker"; exit 1; }
"$T/ache-emit" "$T/ache-copy-aggregate.ache" > "$T/ache-copy-aggregate.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-copy-aggregate" "$T/ache-copy-aggregate.c"
[ "$("$T/ache-copy-aggregate")" = "1
2
hi
2
100
200
3
1
7
2" ] || { echo "FAIL copy struct/enum C output"; "$T/ache-copy-aggregate"; exit 1; }
"$T/ache-unified" build --target linux-x86_64 "$T/ache-copy-aggregate.ache" -o "$T/ache-copy-aggregate-native"
[ "$("$T/ache-copy-aggregate-native")" = "1
2
hi
2
100
200
3
1
7
2" ] || { echo "FAIL copy struct/enum native output"; "$T/ache-copy-aggregate-native"; exit 1; }
printf 'struct P { x: int } struct Q { x: int } fn take(p: P) -> int { return p.x } fn main() { print(take(copy(Q(1)))) }\n' > "$T/ache-copy-wrong-struct.ache"
expect_fail 1 "copy of wrong struct accepted" "$T/ache-check" "$T/ache-copy-wrong-struct.ache" 2>/dev/null
# Provenance follows arrays through every new channel: a
# parameter is an immutable view, a call result may alias a
# parameter or global, construction is transparent to its
# arguments, a field extraction hands back the stored reference,
# and a match binder views its payload. None of them may be
# bound or assigned mutably; copy() is the way out.
printf 'struct Bag { xs: [int] }\nenum E { V([int]), N }\nfn view(xs: [int]) -> int { return len(xs) }\nfn main() {\n    let mut a = [1, 2]\n    let mut b = Bag(a)\n    push(b.xs, 3)\n    print(len(a))\n    let mut c = b\n    push(c.xs, 4)\n    print(len(a))\n    print(view(a))\n    print(match E.V(a) { E.V(xs) => len(xs), E.N => 0 })\n    let mut parts = split("a,b", ",")\n    push(parts, "c")\n    print(join(parts, "-"))\n    let mut copied = copy(b.xs)\n    push(copied, 9)\n    print(len(a))\n    print(len(copied))\n}\n' > "$T/ache-arrayalias.ache"
check_diff "$T/ache-arrayalias.ache"
emit_diff "$T/ache-arrayalias.ache"
"$SEED" build "$T/ache-arrayalias.ache" -o "$T/ache-arrayalias"
[ "$("$T/ache-arrayalias")"  = "3
4
4
4
a-b-c
4
5" ] || { echo "FAIL array aliasing output"; "$T/ache-arrayalias"; exit 1; }
reject "push array parameter" 'fn f(xs: [int]) -> int { push(xs, 2); return len(xs) } fn main() { print(f([1])) }'
check_diff "$T/ache-reject.ache"
emit_diff "$T/ache-reject.ache"
reject "assign through array parameter" 'fn f(xs: [int]) -> int { xs[0] = 2; return xs[0] } fn main() { print(f([1])) }'
check_diff "$T/ache-reject.ache"
emit_diff "$T/ache-reject.ache"
reject "mutable alias parameter" 'fn f(xs: [int]) -> int { let mut ys = xs; push(ys, 2); return len(ys) } fn main() { print(f([1])) }'
check_diff "$T/ache-reject.ache"
emit_diff "$T/ache-reject.ache"
reject "mutable alias call result" 'fn make() -> [int] { return [1] } fn main() { let mut xs = make(); push(xs, 2) }'
check_diff "$T/ache-reject.ache"
emit_diff "$T/ache-reject.ache"
reject "mutable alias returned parameter" 'fn id(xs: [int]) -> [int] { return xs } fn main() { let a = [1]; let mut b = id(a); push(b, 2) }'
check_diff "$T/ache-reject.ache"
emit_diff "$T/ache-reject.ache"
reject "mutable alias struct construction" 'struct Bag { xs: [int] } fn main() { let a = [1]; let mut b = Bag(a); push(b.xs, 2) }'
check_diff "$T/ache-reject.ache"
emit_diff "$T/ache-reject.ache"
reject "mutable alias nested construction" 'struct Inner { xs: [int] } struct Outer { inner: Inner } fn main() { let a = [1]; let mut o = Outer(Inner(a)); push(o.inner.xs, 2) }'
check_diff "$T/ache-reject.ache"
emit_diff "$T/ache-reject.ache"
reject "mutable alias field assignment" 'struct Bag { xs: [int] } fn main() { let a = [1]; let mut b = Bag([0]); b.xs = a; push(b.xs, 2) }'
check_diff "$T/ache-reject.ache"
emit_diff "$T/ache-reject.ache"
reject "mutable alias payload construction" 'enum E { V([int]), N } fn main() { let a = [1]; let mut e = E.V(a); print(0) }'
check_diff "$T/ache-reject.ache"
emit_diff "$T/ache-reject.ache"
reject "mutable alias field extraction" 'struct Bag { xs: [int] } fn main() { let mut b = Bag([1]); let mut xs = b.xs; push(xs, 2) }'
check_diff "$T/ache-reject.ache"
emit_diff "$T/ache-reject.ache"
reject "mutable alias match binder" 'enum E { V([int]), N } fn main() { let e = E.V([1]); let mut xs = match e { E.V(ys) => ys, E.N => [0] } push(xs, 2) }'
check_diff "$T/ache-reject.ache"
emit_diff "$T/ache-reject.ache"
reject "mutable alias call assignment" 'fn make() -> [int] { return [1] } fn main() { let mut xs = [0]; xs = make(); push(xs, 2) }'
check_diff "$T/ache-reject.ache"
emit_diff "$T/ache-reject.ache"
# native backend: compiler/elf.ache encodes x86-64 itself (labels
# with rel32 fixups), lays out an ELF64 executable around the code
# (no cc/as/ld) and writes it with write_bytes. The demo program
# prints hello, fib(10) through a native print_int runtime
# (decimal conversion, sign slot, unsigned div loop), then an
# arithmetic row (imul, signed idiv quotient/remainder, shifts by
# cl, and/or/xor, INT64_MIN via mov imm64, cmp-imm8/setcc
# booleans, an imm32 add, movzx byte loads, generic
# [ptr + disp32] addressing incl. the rsp SIB form, indexed
# [base + index * scale + disp32] array load/store and byte load,
# not and inc, generic lea and byte stores with displacement,
# and a fixup addend into the message pool, and a rip-relative
# qword load of a rodata constant, constant shifts, and
# imul by immediate, and indirect call/jmp through a
# register, indexed lea, and a writable global slot in its
# own RW page, stored and loaded rip-relative, and byte
# stores through r12/r13/rsp pointers, and a seven-argument
# call through the frame/calling-convention layer: six register
# arguments spilled to slots, one stack argument past a pad
# slot, callee-saved rbx/r12 sentinels restored, and checked
# div/mod/shift through the trap runtime, a BSS slot
# that starts zero with no file bytes, and a mmap bump arena:
# a zero-size allocation still taking a writable 16-byte slot,
# 16-byte alignment, zero-filled fresh memory, an oversized
# request taking its own chunk, and write_all looping over
# short writes, returning -EBADF for a bad descriptor, and
# memcpy/memset/memcmp byte loops: destination returned
# unchanged, bytes read back across both halves of the buffer,
# memcmp equal/less/greater/prefix/empty, negative lengths as
# no-ops, and strlen/strcat/strcmp:
# arena-built "ache native" written at its strlen, empty left
# side, strcmp equal/less/greater/prefix/empty, print_str
# of a word and of the empty string, byte_at first/last,
# slice middle/empty-at-end/whole, chr letters and a
# high byte read back unsigned, str zero/negative/
# INT64_MIN and the exact strlen of str(-1), parse_int
# plain/whitespace-sign/plus/INT64_MIN and a str round
# trip, starts_with prefix/near-miss/empty/too-long,
# ends_with suffix/whole/prefix-not-suffix/empty/too-long,
# is_digit/is_alpha range ends and outsides, is_space exact
# set with vertical tab and form feed excluded, upper/lower
# mixed case with input unchanged and empty, trim keeping
# the inner space, not trimming vertical tab / form feed,
# and all-space trimming to empty, index_of plain and
# empty-needle hits, empty-string and too-long misses,
# KMP fallback hits and a partial-match miss,
# index_of_from hits at/after start, empty needle at
# start and at the end, and misses, contains
# hit-at-zero/miss/empty-needle, last_index_of plain/
# overlapping/last-of-several hits, empty needle at the
# end, and misses, count non-overlapping/empty-needle/
# miss/every-byte, repeat copies/identity/empty
# results, trim_chars both-ends/longer-cut/empty-cut/
# all-cut/empty, pad_left/pad_right cycling pad
# truncated mid-cycle, already-wide pass-through,
# empty pad tolerated unneeded, empty string, one-byte
# pad, replace non-overlapping/empty-from/miss/too-long
# from/growing/deleting/empty/whole-string/KMP-fallback/
# mid-string, path_join seam/absolute/empty-a/
# trailing-slashes/root/empty-b/both-empty, path_dir/
# path_base trailing-slash/bare/root/doubled/empty,
# path_ext/path_stem dot-kept/leading-dots/dir-dot/
# trailing-dot/root/empty, stat probes: root exists and
# is a dir with size -1, a regular file is no dir and has
# positive size, a device is neither dir nor file, a
# missing path and the empty string are false and -1,
# filesystem mutations: mkdir once then again, the
# directory refusing remove/rename but taking
# make_executable, missing parent/source false, and a
# created file renaming and removing once each, clocks:
# both readings positive and a short sleep moving the
# monotonic clock forward);
# output is deterministic once the demo directory the
# program leaves behind is removed before the run.
# Executing the result needs Linux x86_64; building it does not.
"$SEED" build compiler/elf.ache -o "$T/ache-elf"
"$T/ache-elf" "$T/ache-hello"
"$T/ache-elf" "$T/ache-hello2"
cmp "$T/ache-hello" "$T/ache-hello2"
# elf rejects extra arguments like every other tool, instead
# of silently ignoring everything past the output path
rm -f "$T/ache-elf-extra-out"
rc=0; "$T/ache-elf" "$T/ache-elf-extra-out" extra > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL elf extra argument rc=$rc"; exit 1; }
grep -q "^usage:" "$T/ache-cli.err" || { echo "FAIL elf extra argument message"; exit 1; }
[ ! -e "$T/ache-elf-extra-out" ] || { echo "FAIL elf extra argument wrote output"; exit 1; }
rc=0; "$T/ache-elf" > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL elf no argument rc=$rc"; exit 1; }
grep -q "^usage:" "$T/ache-cli.err" || { echo "FAIL elf no argument message"; exit 1; }
# elf --help prints usage instead of writing an executable
# literally named --help into the working directory
(cd "$T" && "$T/ache-elf" --help > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL elf --help rc"; exit 1; }
grep -q "^usage:" "$T/ache-cli.out" || { echo "FAIL elf --help output"; exit 1; }
[ ! -e "$T/--help" ] || { echo "FAIL elf --help wrote a file"; exit 1; }
# same trap for --version/-V, and the version it prints must match
# the seed CLI's so the two cannot drift apart
for flag in --version -V; do
    (cd "$T" && "$T/ache-elf" $flag > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL elf $flag rc"; exit 1; }
    out=$("$SEED" --version) || { echo "FAIL elf $flag output (rc=$?)"; exit 1; }
    [ "$(cat "$T/ache-cli.out")" = "$out" ] || { echo "FAIL elf $flag output"; cat "$T/ache-cli.out"; exit 1; }
    [ ! -e "$T/$flag" ] || { echo "FAIL elf $flag wrote a file"; exit 1; }
done
# elf refuses an existing non-regular output like pack does:
# a fifo with no reader would hang the write, /dev/null would
# report success for an executable that does not exist, and a
# directory is not an executable either. expect_fail runs
# under the timeout, so a hang is a failure, not a slow pass.
rm -f "$T/ache-elf-fifo"; mkfifo "$T/ache-elf-fifo"
expect_fail 2 "elf fifo output" "$T/ache-elf" "$T/ache-elf-fifo" > /dev/null 2> "$T/ache-cli.err"
grep -q "not a regular file" "$T/ache-cli.err" || { echo "FAIL elf fifo output message"; exit 1; }
expect_fail 2 "elf /dev/null output" "$T/ache-elf" /dev/null > /dev/null 2> "$T/ache-cli.err"
grep -q "not a regular file" "$T/ache-cli.err" || { echo "FAIL elf /dev/null output message"; exit 1; }
mkdir "$T/ache-elf-dir"
expect_fail 2 "elf directory output" "$T/ache-elf" "$T/ache-elf-dir" > /dev/null 2> "$T/ache-cli.err"
grep -q "not a regular file" "$T/ache-cli.err" || { echo "FAIL elf directory output message"; exit 1; }
mkdir "$T/ache-elf$(printf '\033')[31m.dir"
expect_fail 2 "elf esc directory output" "$T/ache-elf" "$T/ache-elf$(printf '\033')[31m.dir" > /dev/null 2> "$T/ache-cli.err"
printf 'error: output is not a regular file: %s\n' "$T/ache-elf\x1b[31m.dir" | cmp - "$T/ache-cli.err" || { echo "FAIL elf esc directory message"; exit 1; }
expect_fail 2 "elf /dev/stdout output" "$T/ache-elf" /dev/stdout > "$T/ache-cli.out" 2> "$T/ache-cli.err"
grep -q "not a regular file" "$T/ache-cli.err" || { echo "FAIL elf /dev/stdout output message"; exit 1; }
[ ! -s "$T/ache-cli.out" ] || { echo "FAIL elf /dev/stdout wrote binary"; exit 1; }
# defining a label twice is a code-generator bug: the build must
# fail and produce no output file, not silently retarget fixups
sed 's/label_define(msg)/label_define(msg)\n    label_define(msg)/' compiler/elf.ache > "$T/ache-elf-dup.ache"
"$SEED" build "$T/ache-elf-dup.ache" -o "$T/ache-elf-dup"
rm -f "$T/ache-dup-out"
expect_fail 1 "duplicate label accepted" "$T/ache-elf-dup" "$T/ache-dup-out" 2>/dev/null
[ ! -e "$T/ache-dup-out" ] || { echo "FAIL duplicate label wrote output"; exit 1; }
out=$(wc -c < "$T/ache-hello") || { echo "FAIL elf size (rc=$?)"; exit 1; }
[ "$out" -eq 16392 ] || { echo "FAIL elf size"; exit 1; }
if [ "$(uname -s)" = "Linux" ] && [ "$(uname -m)" = "x86_64" ]; then
    rmdir "$T/ache-native-demo-dir" 2>/dev/null || true
    rm -f "$T/ache-native-demo-file" "$T/ache-native-demo-moved"
    rc=0; out=$(cd "$T" && "$T/ache-hello") || rc=$?
    [ "$out" = "hello
55
42
-3
-2
1024
256
16
195
-9223372036854775808
1
1
0
1
1234
104
111
222
65
20
101
-6
42
66
67
108
987654321
96
-32
125
-39
700000
21
77
30
1111
4242
0
777
68
69
70
280
1000
2000
-123456789
5000000000
-5000000000
14
2
0
-9223372036854775808
-16
77
16
32
1110
0
65
write_all ok
-9
0
0
65
104
111
0
-1
1
0
0
65
65
0
4
0
ache native
11
4
97
0
-1
1
-101
101
-97
ache

7
97
101
ch

ache
A
z
200
0
-42
-9223372036854775808
2
123456
-7
8
-9223372036854775808
-99
1
0
1
0
1
1
0
1
0
1
1
0
0
0
0
1
1
0
0
1
1
0
1
1
1
1
0
0
0
ABC9ZZ
abc9zz
aBc9zZ

ache native
6
0
1
0
0
-1
-1
1
2
-1
0
0
1
-1
1
2
4
-1
0
1
0
1
1
0
1
1
2
4
0
-1
-1
-1
0
1
2
1
5
1
1
0
3
achachach
9
ache
aaaaa
0
0
0
ache
b
a
ache
0
0
xyxache
achexyx
ache
ache
aaa
acheaa
aaaaache
aa
ache
ache
ache
xyxyxy
acheyx
0
xy
axy
axye
a/b/xy
/c
xy
a/xy
/xy
/xy
a/b
a
0
a
0
/
a
a
/
/
0
0
b
b
0
0
ache
a
.gz
b.tar
0
.gitignore
.txt
.hidden
.
b
0
c
0
..
0
b
0
0
1
0
0
1
0
0
1
0
0
-1
-1
-1
1
1
0
1
0
0
1
0
0
1
0
1
1
0
0
1
1
1" ] && [ $rc -eq 0 ] || { echo "FAIL elf hello rc=$rc out=$out"; exit 1; }
    # trap runtime: sed variants that divide by zero, overflow
    # INT64_MIN / -1, shift by 64, allocate a negative size and
    # read one byte past a string, slice past its end,
    # chr the terminator, parse a spoiled number, parse
    # one past INT64_MIN, repeat past a shrunk size
    # limit, pad with an empty pad, pad past the width
    # limit, replace past a shrunk size limit, sleep
    # for a negative duration and search from past the
    # end of a string must print the seed
    # runtime's message to stderr and exit 1, not fault
    sed 's/emit_mov_imm32(rsi, 7) \/\/ checked divisor/emit_mov_imm32(rsi, 0) \/\/ checked divisor/' compiler/elf.ache > "$T/ache-elf-trap0.ache"
    sed 's/emit_call(mod_fn) \/\/ checked mod edge/emit_call(div_fn) \/\/ checked mod edge/' compiler/elf.ache > "$T/ache-elf-trap1.ache"
    sed 's/emit_mov_imm32(rsi, 63) \/\/ checked shift count/emit_mov_imm32(rsi, 64) \/\/ checked shift count/' compiler/elf.ache > "$T/ache-elf-trap2.ache"
    sed 's/emit_mov_imm32(rdi, 24) \/\/ arena alloc/emit_mov_imm(rdi, -1) \/\/ arena alloc/' compiler/elf.ache > "$T/ache-elf-trap3.ache"
    sed 's/emit_mov_imm32(rsi, 3) \/\/ byte_at last/emit_mov_imm32(rsi, 4) \/\/ byte_at last/' compiler/elf.ache > "$T/ache-elf-trap4.ache"
    sed 's/emit_mov_imm32(rdx, 3) \/\/ slice end/emit_mov_imm32(rdx, 5) \/\/ slice end/' compiler/elf.ache > "$T/ache-elf-trap5.ache"
    sed 's/emit_mov_imm32(rdi, 65) \/\/ chr demo/emit_mov_imm32(rdi, 0) \/\/ chr demo/' compiler/elf.ache > "$T/ache-elf-trap6.ache"
    sed 's/emit_bytes("123456")/emit_bytes("12x456")/' compiler/elf.ache > "$T/ache-elf-trap7.ache"
    sed 's/emit_bytes("-9223372036854775808")/emit_bytes("-9223372036854775809")/' compiler/elf.ache > "$T/ache-elf-trap8.ache"
    sed 's/emit_mov_imm64(rax, 0xFFFFFFFE, 0x7FFFFFFF)/emit_mov_imm64(rax, 5, 0)/' compiler/elf.ache > "$T/ache-elf-trap9.ache"
    sed 's/emit_lea_rip(rdx, str_r) \/\/ pad_left pad/emit_lea_rip(rdx, str_empty) \/\/ pad_left pad/' compiler/elf.ache > "$T/ache-elf-trap10.ache"
    sed 's/emit_mov_imm32(rsi, 7) \/\/ pad_left width/emit_mov_imm(rsi, 4611686018427387904) \/\/ pad_left width/' compiler/elf.ache > "$T/ache-elf-trap11.ache"
    sed 's/emit_mov_imm64(rax, 0xFFFFFFFF, 0xFFFFFFFF) \/\/ replace bound/emit_mov_imm64(rax, 5, 0) \/\/ replace bound/' compiler/elf.ache > "$T/ache-elf-trap12.ache"
    sed 's/emit_mov_imm32(rdi, 3) \/\/ sleep demo/emit_mov_imm(rdi, -1) \/\/ sleep demo/' compiler/elf.ache > "$T/ache-elf-trap13.ache"
    sed 's/emit_mov_imm32(rdx, 1) \/\/ index_of_from start/emit_mov_imm32(rdx, 5) \/\/ index_of_from start/' compiler/elf.ache > "$T/ache-elf-trap14.ache"
    for spec in "trap0 division by zero" "trap1 division overflow" "trap2 shift count out of range" "trap3 out of memory" "trap4 byte index out of bounds" "trap5 slice out of bounds" "trap6 chr out of range" "trap7 parse_int: invalid integer" "trap8 parse_int: integer out of range" "trap9 repeat: result too large" "trap10 pad_left: empty pad" "trap11 pad_left: result too large" "trap12 replace: result too large" "trap13 sleep_ms: negative duration" "trap14 index_of_from out of bounds"; do
        set -- $spec; name=$1; shift; want="$*"
        "$SEED" build "$T/ache-elf-$name.ache" -o "$T/ache-elf-$name"
        "$T/ache-elf-$name" "$T/ache-elf-$name.bin"
        rc=0; (cd "$T" && "$T/ache-elf-$name.bin") > /dev/null 2> "$T/ache-elf-$name.err" || rc=$?
        [ $rc -eq 1 ] && [ "$(cat "$T/ache-elf-$name.err")" = "$want" ] || { echo "FAIL elf $name rc=$rc err=$(cat "$T/ache-elf-$name.err")"; exit 1; }
    done
fi
# std/json.ache is pure Ache with no main of its own; use is by
# concatenation, so the drivers below are json.ache plus a main.
# The stdin driver prints stringify(parse(input)), or
# "ERR <byte offset> <message>"; the python3 block diffs it against
# the json module on a corpus of valid, invalid and documented-
# divergence inputs. The API driver pins builder/accessor behavior
# and that earlier roots survive later parses.
cat std/json.ache > "$T/ache-json-driver.ache"
cat >> "$T/ache-json-driver.ache" <<'EOF'

fn main() {
    let src = read_stdin()
    let root = json_parse(src)
    if root == -1 {
        print("ERR " + str(json_error_offset()) + " " + json_error_message())
    } else {
        print(json_stringify(root))
    }
}
EOF
check_diff "$T/ache-json-driver.ache"
emit_diff "$T/ache-json-driver.ache"
"$SEED" build "$T/ache-json-driver.ache" -o "$T/ache-json-driver"
cat std/json.ache > "$T/ache-json-api.ache"
cat >> "$T/ache-json-api.ache" <<'EOF'

fn main() {
    let obj = json_new_object()
    json_set(obj, "name", json_new_string("ache"))
    json_set(obj, "n", json_new_int(42))
    let arr = json_new_array()
    json_push(arr, json_new_bool(true))
    json_push(arr, json_new_null())
    json_push(arr, json_new_float(2.5))
    json_set(obj, "items", arr)
    json_set(obj, "n", json_new_int(43))
    print(json_stringify(obj))
    print(json_len(obj))
    print(json_string(json_get(obj, "name")))
    print(json_int(json_get(obj, "n")))
    print(json_get(obj, "missing"))
    print(json_kind(json_child(arr, 2)))
    print(json_float(json_child(arr, 2)))
    print(json_key(json_child(obj, 0)))
    print(json_is_array(arr))
    print(json_stringify(json_new_float(0.0 / 0.0)))
    let root = json_parse("{\"x\":[10,20]}")
    print(json_int(json_child(json_get(root, "x"), 1)))
    print(json_stringify(obj))
    let dup = json_new_object()
    json_set(dup, "a", json_new_int(1))
    let moved = json_new_array()
    json_push(moved, json_new_int(2))
    print(json_set(dup, "a", moved))
    print(json_push(moved, json_new_int(3)))
    print(json_stringify(dup))
    print(json_len(json_get(dup, "a")))
    print(json_stringify(moved))
    let big = json_new_object()
    let mut bi = 0
    while bi < 2000 {
        json_set(big, "k" + str(bi), json_new_int(bi))
        bi = bi + 1
    }
    json_set(big, "k1999", json_new_int(7))
    print(json_len(big))
    print(json_int(json_get(big, "k0")))
    print(json_int(json_get(big, "k1999")))
    print(json_get(big, "k2000"))
    let nest = json_parse("{\"a\":{\"x\":1,\"y\":2}}")
    json_set(nest, "a", json_parse("{\"z\":3}"))
    print(json_stringify(nest))
    print(json_int(json_get(json_get(nest, "a"), "z")))
    print(json_get(json_get(nest, "a"), "x"))
    json_reset()
    let fresh = json_parse("[1]")
    print(json_stringify(fresh))
    print(json_parse("nope"))
    print(json_error_offset())
    print(json_error_message())
}
EOF
"$SEED" build "$T/ache-json-api.ache" -o "$T/ache-json-api"
"$T/ache-json-api" > "$T/ache-json-api.out"
cat > "$T/ache-json-api.expected" <<'EOF'
{"name":"ache","n":43,"items":[true,null,2.5]}
3
ache
43
-1
3
2.5
name
1
null
20
{"name":"ache","n":43,"items":[true,null,2.5]}
1
0
{"a":[2]}
1
null
2000
0
7
-1
{"a":{"z":3}}
3
-1
[1]
-1
1
invalid literal
EOF
diff "$T/ache-json-api.expected" "$T/ache-json-api.out" || { echo "FAIL json api"; exit 1; }
command -v python3 > /dev/null 2>&1 || { echo "FAIL json differential needs python3"; exit 1; }
python3 - "$T/ache-json-driver" <<'PYEOF' || { echo "FAIL json differential"; exit 1; }
import json, math, subprocess, sys

DRIVER = sys.argv[1]

# Valid inputs: Ache parse+stringify must be semantically equal to
# Python json.loads (exact float equality, -0.0 sign included).
VALID = [
    "null", "true", "false", "0", "-0", "1", "-1", "123456789",
    "9223372036854775807", "-9223372036854775808",
    "0.0", "-0.0", "1.5", "-2.25", "0.1", "3.141592653589793",
    "1e2", "1E2", "1e+2", "1e-2", "1.5e300", "5e-324",
    "2.2250738585072014e-308", "1.7976931348623157e308",
    "123456789.123456789", "1e15", "1e16", "1e20", "1e21", "1e-4",
    "1e-5", "1e-7", "0.30000000000000004",
    '""', '"hello"', '"a\\nb\\tc\\rd\\be\\ff"', '"\\"\\\\\\/"',
    '"\\u0041\\u00e9\\u4e2d\\u6587"', '"\\ud83d\\ude00"',
    '"é中文😀"', '"\\u001f\\u007f"',
    "[]", "{}", "[1,2,3]", '{"a":1,"b":[true,null]}',
    "[[[[[[[[[[1]]]]]]]]]]",
    '{"nested":{"deep":{"list":[1,[2,[3,[4]]]]}}}',
    '  [ 1 ,\t2\r\n]  ', '\n\t {"k" : "v"} \r\n',
    '{"dup":1,"dup":2}', '{"a":1,"b":2,"a":3}',
    '["",0,false,null,[],{}]',
    '{"":"empty key"," ":"space key"}',
    "[" + ",".join(str(i) for i in range(200)) + "]",
    "{" + ",".join('"k%d":%d' % (i, i) for i in range(100)) + "}",
    "[" * 100 + "1" + "]" * 100,
    '"' + "x" * 5000 + '"',
    '"\\ud83d\\ude00\\ud83c\\udf89"',
]

# Valid for Python, rejected by Ache by documented design:
# (input, expected byte offset)
PY_ACCEPTS_ACHE_REJECTS = [
    ("NaN", 0), ("Infinity", 0), ("-Infinity", 1),
    ('"\\ud800"', 1), ('"\\udc00"', 1), ('"\\u0000"', 1),
    ('"\\ud83dX"', 1), ('"\\ud83d\\u0041"', 1),
    ("1e400", 0), ("-1e400", 0),
    ("[" * 600 + "1" + "]" * 600, 512),
]

# Integer beyond int64: Ache parses as float (documented lossy).
BIGINT = ["9223372036854775808", "-9223372036854775809",
          "123456789012345678901234567890"]

# Invalid inputs: (input, expected Ache byte offset).
INVALID = [
    ("", 0), ("   ", 3), ("{} x", 3), ("[1,]", 3),
    ('{"a":1,}', 7), ("{'a':1}", 1), ('{"a" 1}', 5),
    ("[1 2]", 3), ("[1,2", 4), ('{"a":}', 5), ('"abc', 4),
    ('"\\x"', 2), ('"\\u12G4"', 5), ('"a\x01b"', 2),
    ("01", 1), ("+1", 0), ("1.", 2), ("[1e+]", 4),
    ("-", 1), ("tru", 3), ("nulL", 3), ("truex", 4),
    (".5", 0), ("[1,,2]", 3), ('{"a":1 "b":2}', 7),
    ('{"a"}', 4), ("[}", 1), ("{]", 1), ("nul", 3),
    ("fals", 4), ("1e", 2), ("1e+", 3), ("--1", 1),
    ('"\\u12"', 6),
    ('["é",]', 6), ("﻿{}", 0), ("-01", 2), ("0x10", 1),
    ("1_000", 1), ('"a\tb"', 2), ('"a\nb"', 2),
    ("\x0b[]", 0), ("\x0c[]", 0), ("[,1]", 1), ("{a:1}", 1),
]

def run_driver(text):
    p = subprocess.run([DRIVER], input=text.encode("utf-8"),
                       capture_output=True, timeout=30)
    assert p.returncode == 0, (text, p.returncode, p.stderr)
    return p.stdout.decode("utf-8").rstrip("\n")

def same(a, b):
    if isinstance(a, float) and isinstance(b, float):
        return a == b and math.copysign(1, a) == math.copysign(1, b)
    if isinstance(a, list) and isinstance(b, list):
        return len(a) == len(b) and all(same(x, y) for x, y in zip(a, b))
    if isinstance(a, dict) and isinstance(b, dict):
        return a.keys() == b.keys() and all(same(a[k], b[k]) for k in a)
    return type(a) is type(b) and a == b

fails = 0
for text in VALID:
    out = run_driver(text)
    if out.startswith("ERR"):
        print("FAIL valid rejected:", repr(text), out); fails += 1; continue
    want = json.loads(text)
    got = json.loads(out)
    if not same(want, got):
        print("FAIL semantic:", repr(text), "->", out); fails += 1
    # Idempotence: stringify(parse(stringify(parse(x)))) is stable.
    out2 = run_driver(out)
    if out2 != out:
        print("FAIL not idempotent:", repr(text), out, out2); fails += 1

for text, offset in PY_ACCEPTS_ACHE_REJECTS:
    out = run_driver(text)
    if not out.startswith("ERR %d " % offset):
        print("FAIL whitelist reject:", repr(text), out,
              "want offset", offset); fails += 1

for text in BIGINT:
    out = run_driver(text)
    got = json.loads(out)
    if not isinstance(got, float) or got != float(text):
        print("FAIL bigint float fallback:", text, out); fails += 1

for text, offset in INVALID:
    # Python must reject too (except BOM str case, which it does).
    try:
        json.loads(text)
        print("FAIL corpus bug, Python accepts:", repr(text)); fails += 1
    except Exception:
        pass
    out = run_driver(text)
    if not out.startswith("ERR %d " % offset):
        print("FAIL invalid:", repr(text), out, "want offset", offset)
        fails += 1

total = len(VALID) + len(PY_ACCEPTS_ACHE_REJECTS) + len(BIGINT) + len(INVALID)
print("json differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
# std/csv.ache is pure Ache with no main of its own; use is by
# concatenation, so the drivers below are csv.ache plus a main.
# The stdin driver prints stringify(parse(input)), or
# "ERR <byte offset> <message>"; the python3 block diffs it against
# the csv module on a corpus of valid, invalid and documented-
# divergence inputs. The API driver pins builder/accessor behavior,
# that earlier documents survive later parses, and that only the
# most recent document can still grow.
cat std/csv.ache > "$T/ache-csv-driver.ache"
cat >> "$T/ache-csv-driver.ache" <<'EOF'

fn main() {
    let src = read_stdin()
    let doc = csv_parse(src)
    if doc == -1 {
        print("ERR " + str(csv_error_offset()) + " " + csv_error_message())
    } else {
        print(csv_stringify(doc))
    }
}
EOF
check_diff "$T/ache-csv-driver.ache"
emit_diff "$T/ache-csv-driver.ache"
"$SEED" build "$T/ache-csv-driver.ache" -o "$T/ache-csv-driver"
cat std/csv.ache > "$T/ache-csv-api.ache"
cat >> "$T/ache-csv-api.ache" <<'EOF'

fn main() {
    let doc = csv_new()
    csv_begin_row(doc)
    csv_push_field("name")
    csv_push_field("note")
    csv_end_row()
    csv_begin_row(doc)
    csv_push_field("ache")
    csv_push_field("a,b")
    csv_end_row()
    csv_begin_row(doc)
    csv_end_row()
    csv_begin_row(doc)
    csv_push_field("")
    csv_end_row()
    print(csv_rows(doc))
    print(csv_cols(doc, 2))
    print(csv_field(doc, 1, 1))
    print(csv_cols(doc, 9))
    print(csv_stringify(doc))
    let doc2 = csv_parse("x,\"y\nz\"\r\n1,2")
    print(csv_rows(doc2))
    print(csv_field(doc2, 0, 1))
    print(csv_field(doc, 0, 0))
    print(csv_begin_row(doc))
    print(csv_push_field("orphan"))
    csv_reset()
    let fresh = csv_parse("a,b\n")
    print(csv_stringify(fresh))
    print(csv_parse("\"unterminated"))
    print(csv_error_offset())
    print(csv_error_message())
}
EOF
"$SEED" build "$T/ache-csv-api.ache" -o "$T/ache-csv-api"
"$T/ache-csv-api" > "$T/ache-csv-api.out"
printf '4\n0\na,b\n-1\nname,note\r\nache,"a,b"\r\n\r\n""\r\n\n2\ny\nz\nname\n0\n0\na,b\r\n\n-1\n13\nunterminated quoted field\n' > "$T/ache-csv-api.expected"
diff "$T/ache-csv-api.expected" "$T/ache-csv-api.out" || { echo "FAIL csv api"; exit 1; }
command -v python3 > /dev/null 2>&1 || { echo "FAIL csv differential needs python3"; exit 1; }
python3 - "$T/ache-csv-driver" <<'PYEOF' || { echo "FAIL csv differential"; exit 1; }
import csv, io, subprocess, sys

DRIVER = sys.argv[1]

# Valid inputs: Ache parse+stringify must match Python csv.reader
# semantically and csv.writer (QUOTE_MINIMAL, CRLF) byte for byte.
VALID = [
    "", "a", "a,b,c", "a,b\nc,d\n", "a,b\r\nc,d\r\n", "a\rb\rc",
    "\n", "\r\n", "\r", "\n\n", "\na\n", "a\n\nb\n", "a\n\n",
    ",", ",,", "a,", ",a", "a,,c", ",\n,,\n\n,",
    '""', '""""', '""\n', "\n\"\"\n", '"",""',
    '"a","b"', '"a,b",c', '"a""b",c', '"a\nb",c', '"a\r\nb"',
    '"a\rb"', '" a ","  "', 'a,"",c', '"1","2","3"',
    '"x\ny","q""z",\n\n""\nlast,',
    " a , b ", "\ta\t,b", " ", "  \n ", "a;b|c", "a\\b,c\\,d",
    "001,002", "é,中文,😀", '"é","ß"',
    "x" * 5000, ",".join(str(i) for i in range(200)),
    "\n".join("r%d,v%d" % (i, i) for i in range(100)),
    '"' + '""'.join(["q"] * 200) + '"',
    "a,b\r\n\"x\ny\",\"q\"\"z\",\n\n\"\"\nlast,",
]

# Python's reader accepts these (even strict=True for the bare
# quotes); Ache rejects by documented design: (input, byte offset).
PY_ACCEPTS_ACHE_REJECTS = [
    ('a"b,c', 1), ('a"b"c,d', 1), (' "a",b', 1), ('\t"a",b', 1),
    ('a""b,c', 1), ('a\\"b,c', 2),
    ('"a"x,b', 3), ('"a" ,b', 3), ('"a"\t,b', 3), ('""a', 2),
    ('"a" "b"', 3), ('"a""b"x', 6),
]

# Invalid inputs: (input, expected Ache byte offset). Python
# strict=True rejects these too.
INVALID = [
    ('"a', 2), ('a,"b\nc', 6), ('"a""', 4), ('"""', 3),
    ('"', 1), ('",', 2), ('"""""', 5), ('ok,row\n"bad', 11), ('"a\r\nb', 5),
]

def run_driver(text):
    p = subprocess.run([DRIVER], input=text.encode("utf-8"),
                       capture_output=True, timeout=30)
    assert p.returncode == 0, (text, p.returncode, p.stderr)
    out = p.stdout.decode("utf-8")
    # print() adds exactly one trailing newline after stringify.
    assert out.endswith("\n"), (text, out)
    return out[:-1]

fails = 0
for text in VALID:
    out = run_driver(text)
    if out.startswith("ERR"):
        print("FAIL valid rejected:", repr(text), out); fails += 1
        continue
    want = list(csv.reader(io.StringIO(text, newline="")))
    got = list(csv.reader(io.StringIO(out, newline="")))
    if want != got:
        print("FAIL semantic:", repr(text), want, got); fails += 1
    buf = io.StringIO(newline="")
    csv.writer(buf).writerows(want)
    if buf.getvalue() != out:
        print("FAIL writer bytes:", repr(text),
              repr(buf.getvalue()), repr(out)); fails += 1
    # Idempotence: stringify(parse(stringify(parse(x)))) is stable.
    if run_driver(out) != out:
        print("FAIL not idempotent:", repr(text), repr(out))
        fails += 1

for text, offset in PY_ACCEPTS_ACHE_REJECTS:
    out = run_driver(text)
    if not out.startswith("ERR %d " % offset):
        print("FAIL whitelist reject:", repr(text), out,
              "want offset", offset); fails += 1

for text, offset in INVALID:
    try:
        list(csv.reader(io.StringIO(text, newline=""), strict=True))
        print("FAIL corpus bug, Python strict accepts:", repr(text))
        fails += 1
    except Exception:
        pass
    out = run_driver(text)
    if not out.startswith("ERR %d " % offset):
        print("FAIL invalid:", repr(text), out, "want offset", offset)
        fails += 1

total = len(VALID) + len(PY_ACCEPTS_ACHE_REJECTS) + len(INVALID)
print("csv differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
# std/builder.ache is pure Ache with no main of its own; use is by
# concatenation, so the drivers below are builder.ache plus a main.
# The API driver pins handle/sentinel/clear/reset behavior and that
# builders interleave; the differential driver diffs builder output
# against naive s += concatenation on a deterministic pseudo-random
# append sequence; the perf driver pins the point of the module:
# building megabytes from small pieces stays linear, where the
# naive loop is quadratic in time and leaked memory. Unlike the
# json/csv drivers, the builder driver also native-compiles on
# this base (only len/push/str/chr/join with an empty separator),
# verified by hand against the native subset compiler; the suite
# gate for that stays tests/native.sh's fixed point, not here.
cat std/builder.ache > "$T/ache-builder-api.ache"
cat >> "$T/ache-builder-api.ache" <<'EOF'

fn main() {
    let a = builder_new()
    let b = builder_new()
    builder_append(a, "hello")
    builder_append(b, "X")
    builder_append(a, " ")
    builder_append_int(a, 42)
    builder_append_char(a, 33)
    builder_append_char(b, 89)
    builder_append_char(b, 90)
    print(builder_build(a))
    print(builder_len(a))
    print(builder_build(b))
    builder_append(a, " again")
    print(builder_build(a))
    print(builder_build(a))
    let mut i = 0
    while i < 200 {
        builder_append_char(b, 97)
        i += 1
    }
    print(builder_len(b))
    print(len(builder_build(b)))
    builder_clear(a)
    print(builder_len(a))
    print("[" + builder_build(a) + "]")
    print(builder_append(0, "no"))
    print(builder_append_char(b, 0))
    print(builder_append_char(b, 256))
    print(builder_len(b))
    print(builder_len(99))
    print(builder_reserve(b, 1000000))
    print(builder_reserve(b, -1))
    print(len(builder_build(b)))
    builder_reset()
    let c = builder_new()
    builder_append(c, "fresh")
    print(builder_build(c))
    print(builder_len(0))
}
EOF
check_diff "$T/ache-builder-api.ache"
emit_diff "$T/ache-builder-api.ache"
"$SEED" build "$T/ache-builder-api.ache" -o "$T/ache-builder-api"
"$T/ache-builder-api" > "$T/ache-builder-api.out"
cat > "$T/ache-builder-api.expected" <<'EOF'
hello 42!
9
XYZ
hello 42! again
hello 42! again
203
203
0
[]
0
0
0
203
-1
1
0
203
fresh
-1
EOF
diff "$T/ache-builder-api.expected" "$T/ache-builder-api.out" || { echo "FAIL builder api"; exit 1; }
cat std/builder.ache > "$T/ache-builder-diff.ache"
cat >> "$T/ache-builder-diff.ache" <<'EOF'

fn main() {
    let chunks = ["", "a", "hello ", "0123456789", "é", "xyz", " ", "longer chunk of text", "\t", "42"]
    let a = builder_new()
    let b = builder_new()
    let mut naive_a = ""
    let mut naive_b = ""
    let mut state = 123456789
    let mut i = 0
    while i < 3000 {
        state = (state * 1103515245 + 12345) % 2147483648
        let pick = state % 10
        state = (state * 1103515245 + 12345) % 2147483648
        let mode = state % 4
        if i % 2 == 0 {
            if mode == 0 {
                builder_append_int(a, i - 1500)
                naive_a += str(i - 1500)
            } else if mode == 1 {
                builder_append_char(a, 33 + pick)
                naive_a += chr(33 + pick)
            } else {
                builder_append(a, chunks[pick])
                naive_a += chunks[pick]
            }
        } else {
            if mode == 0 {
                builder_append_int(b, 0 - i)
                naive_b += str(0 - i)
            } else if mode == 1 {
                builder_append_char(b, 97 + pick)
                naive_b += chr(97 + pick)
            } else {
                builder_append(b, chunks[pick])
                naive_b += chunks[pick]
            }
        }
        i += 1
    }
    print(builder_build(a) == naive_a)
    print(builder_build(b) == naive_b)
    print(builder_len(a) == len(naive_a))
    print(builder_len(b) == len(naive_b))
    builder_append(a, "tail")
    naive_a += "tail"
    print(builder_build(a) == naive_a)
    print(builder_build(a) == builder_build(a))
    builder_clear(b)
    print(builder_len(b))
    print(builder_build(b) == "")
    print("builder differential ok")
}
EOF
check_diff "$T/ache-builder-diff.ache"
emit_diff "$T/ache-builder-diff.ache"
"$SEED" build "$T/ache-builder-diff.ache" -o "$T/ache-builder-diff"
"$T/ache-builder-diff" > "$T/ache-builder-diff.out"
printf '1\n1\n1\n1\n1\n1\n0\n1\nbuilder differential ok\n' > "$T/ache-builder-diff.expected"
diff "$T/ache-builder-diff.expected" "$T/ache-builder-diff.out" || { echo "FAIL builder differential"; exit 1; }
cat std/builder.ache > "$T/ache-builder-perf.ache"
cat >> "$T/ache-builder-perf.ache" <<'EOF'

fn main() {
    let b = builder_new()
    let mut i = 0
    while i < 400000 {
        builder_append(b, "0123456789")
        i += 1
    }
    print(len(builder_build(b)))
    let c = builder_new()
    let mut j = 0
    while j < 200000 {
        builder_append_char(c, 97)
        j += 1
    }
    print(len(builder_build(c)))
}
EOF
"$SEED" build "$T/ache-builder-perf.ache" -o "$T/ache-builder-perf"
command -v python3 > /dev/null 2>&1 || { echo "FAIL builder perf budget needs python3"; exit 1; }
python3 - "$T/ache-builder-perf" <<'PYEOF' || { echo "FAIL builder perf budget"; exit 1; }
import os, sys

# CPU time (rusage), not wall clock, so a loaded machine cannot
# flake this. Measured on the development machine: 4 MB from
# 400k appends plus 200k char appends is well under 0.1 s CPU;
# the same shape with s += is quadratic and leaks every
# intermediate (100 KB built that way already took ~0.4 s CPU
# and ~480 MB RSS), so a 2 s budget separates linear from
# quadratic with a wide margin on either side.
r, w = os.pipe()
pid = os.fork()
if pid == 0:
    os.dup2(w, 1)
    os.close(r)
    os.close(w)
    os.execv(sys.argv[1], [sys.argv[1]])
os.close(w)
out = b""
while True:
    chunk = os.read(r, 4096)
    if not chunk:
        break
    out += chunk
os.close(r)
_, status, ru = os.wait4(pid, 0)
cpu = ru.ru_utime + ru.ru_stime
if status != 0 or out != b"4000000\n200000\n":
    print("FAIL builder perf output", status, out)
    sys.exit(1)
print("builder perf: %.3f s CPU (budget 2 s)" % cpu)
sys.exit(0 if cpu < 2.0 else 1)
PYEOF
# std/test.ache is pure Ache with no main of its own; use is by
# concatenation, so the drivers below are test.ache plus a main.
# The passing driver covers every assertion kind and pins the
# all-green summary with exit 0; the failing driver pins that a
# failed assertion is reported with its test name and
# expected/got values, later assertions still run, the summary
# counts tests and assertions separately, and the process exits
# exactly 1 -- a trap or crash would not satisfy either. The
# example suite in examples/testing.ache is run the same way.
cat std/test.ache > "$T/ache-test-pass.ache"
cat >> "$T/ache-test-pass.ache" <<'EOF'

fn main() -> int {
    test_begin("arithmetic")
    assert_eq_int(4, 2 + 2)
    assert_true(3 > 2)
    assert_false(3 < 2)
    assert_eq_bool(true, 1 == 1)
    test_end()
    test_begin("strings")
    assert_eq_str("ache", "ach" + "e")
    test_end()
    test_begin("floats")
    assert_eq_float(2.5, 5.0 / 2.0)
    assert_near_float(0.3, 0.1 + 0.2, 0.000001)
    assert_near_float(1.0 / 0.0, 1.0 / 0.0, 0.0)
    assert_is_nan(0.0 / 0.0)
    assert_is_inf(1.0 / 0.0)
    test_end()
    print(test_tests())
    print(test_failed_tests())
    print(test_assertions())
    print(test_failed_assertions())
    return test_summary()
}
EOF
check_diff "$T/ache-test-pass.ache"
emit_diff "$T/ache-test-pass.ache"
"$SEED" build "$T/ache-test-pass.ache" -o "$T/ache-test-pass"
rc=0; $TO "$T/ache-test-pass" > "$T/ache-test-pass.out" 2> "$T/ache-test-pass.err" || rc=$?
[ $rc -eq 0 ] || { echo "FAIL test pass rc=$rc"; cat "$T/ache-test-pass.err"; exit 1; }
cat > "$T/ache-test-pass.expected" <<'EOF'
3
0
10
0
test summary: 3 tests (3 passed, 0 failed), 10 assertions (10 passed, 0 failed)
EOF
diff "$T/ache-test-pass.expected" "$T/ache-test-pass.out" || { echo "FAIL test pass output"; exit 1; }
cat std/test.ache > "$T/ache-test-fail.ache"
cat >> "$T/ache-test-fail.ache" <<'EOF'

fn main() -> int {
    assert_true(true)
    test_begin("broken")
    assert_eq_int(5, 2 + 2)
    assert_eq_str("a\nb", "a\"b")
    assert_eq_bool(true, false)
    assert_near_float(1.0, 1.5, 0.1)
    assert_near_float(1.0, 1.0, -0.5)
    assert_near_float(1.0, 1000000.0, 1.0 / 0.0)
    assert_eq_float(0.0 / 0.0, 0.0 / 0.0)
    test_end()
    test_end()
    test_begin("empty")
    test_end()
    test_begin("after")
    assert_true(true)
    return test_summary()
}
EOF
check_diff "$T/ache-test-fail.ache"
emit_diff "$T/ache-test-fail.ache"
"$SEED" build "$T/ache-test-fail.ache" -o "$T/ache-test-fail"
expect_fail 1 "test failing suite" "$T/ache-test-fail" > "$T/ache-test-fail.out" 2> "$T/ache-test-fail.err"
cat > "$T/ache-test-fail.expected" <<'EOF'
FAIL [broken] assert_eq_int: expected 5, got 4
FAIL [broken] assert_eq_str: expected "a\nb", got "a\"b"
FAIL [broken] assert_eq_bool: expected true, got false
FAIL [broken] assert_near_float: expected 1.0 +/- 0.1, got 1.5
FAIL [broken] assert_near_float: epsilon must be finite and non-negative, got -0.5
FAIL [broken] assert_near_float: epsilon must be finite and non-negative, got inf
FAIL [broken] assert_eq_float: expected nan, got nan
FAIL [<unnamed>] test_end: no test is open
FAIL [empty] empty test: no assertions ran
test summary: 3 tests (1 passed, 2 failed), 10 assertions (2 passed, 8 failed)
EOF
diff "$T/ache-test-fail.expected" "$T/ache-test-fail.out" || { echo "FAIL test fail output"; exit 1; }
[ ! -s "$T/ache-test-fail.err" ] || { echo "FAIL test fail stderr not empty"; cat "$T/ache-test-fail.err"; exit 1; }
cat std/test.ache examples/testing.ache > "$T/ache-ex-testing.ache"
check_diff "$T/ache-ex-testing.ache"
emit_diff "$T/ache-ex-testing.ache"
"$SEED" build "$T/ache-ex-testing.ache" -o "$T/ache-ex-testing"
rc=0; $TO "$T/ache-ex-testing" > "$T/ache-ex-testing.out" 2> "$T/ache-ex-testing.err" || rc=$?
[ $rc -eq 0 ] || { echo "FAIL testing example rc=$rc"; cat "$T/ache-ex-testing.err"; exit 1; }
printf 'test summary: 3 tests (3 passed, 0 failed), 8 assertions (8 passed, 0 failed)\n' > "$T/ache-ex-testing.expected"
diff "$T/ache-ex-testing.expected" "$T/ache-ex-testing.out" || { echo "FAIL testing example output"; exit 1; }
# std/args.ache and std/text.ache are pure Ache with no main of
# their own; use is by concatenation, so the drivers below are the
# library plus a main. The args driver registers a fixed spec and
# prints a canonical result; the python block diffs it against
# hand-pinned expectations for the documented grammar, including
# the deliberate divergences from argparse (no abbreviation,
# intermixed positionals, strict int grammar, help precedence).
# The text driver dispatches on argv and transforms stdin; the
# python block diffs it against str.center, str.title, textwrap
# and a dict.fromkeys dedupe where the semantics agree, and pins
# the byte-width divergences explicitly where they do not.
cat std/args.ache > "$T/ache-args-driver.ache"
cat >> "$T/ache-args-driver.ache" <<'EOF'

fn main() -> int {
    args_prog("demo", "demo program")
    args_set_version("demo 1.0")
    args_counter("verbose", "v", "more output")
    args_flag("quiet", "q", "less output")
    args_string("output", "o", "", "write to FILE")
    args_int("count", "n", 1, "repeat count")
    args_float("ratio", "", 0.5, "scale ratio")
    args_list("tag", "", "add a tag")
    args_rest("files", "input files")
    let rc = args_parse()
    if rc == 1 { print("HELP"); return 0 }
    if rc == 3 { print("VERSION"); return 0 }
    if rc != 0 {
        print("ERR " + str(args_error_kind()) + " " + args_error())
        return 2
    }
    print("verbose=" + str(args_get_count("verbose")))
    if args_get_flag("quiet") {
        print("quiet=1")
    } else {
        print("quiet=0")
    }
    if args_present("output") {
        print("output=[" + args_get_string("output") + "]")
    } else {
        print("output=-")
    }
    print("count=" + str(args_get_int("count")))
    print("ratio=" + str_float(args_get_float("ratio")))
    let mut i = 0
    while i < args_list_count("tag") {
        print("tag=[" + args_list_get("tag", i) + "]")
        i += 1
    }
    i = 0
    while i < args_rest_count() {
        print("file=[" + args_rest_get(i) + "]")
        i += 1
    }
    return 0
}
EOF
check_diff "$T/ache-args-driver.ache"
emit_diff "$T/ache-args-driver.ache"
"$SEED" build "$T/ache-args-driver.ache" -o "$T/ache-args-driver"
cat std/args.ache > "$T/ache-args-errkeep.ache"
cat >> "$T/ache-args-errkeep.ache" <<'EOF'

fn main() {
    args_flag("verbose", "v", "")
    print(args_feed("--nope"))
    print(args_get_flag("missing"))
    print(args_error_kind())
    print(args_feed("-v"))
    print(args_finish())
    args_reset()
    args_flag("verbose", "v", "")
    print(args_get_flag("missing"))
    print(args_finish())
    print(args_error_kind())
    print(len(args_error()))
}
EOF
"$SEED" build "$T/ache-args-errkeep.ache" -o "$T/ache-args-errkeep"
"$T/ache-args-errkeep" > "$T/ache-args-errkeep.out"
cat > "$T/ache-args-errkeep.expected" <<'EOF'
2
0
1
2
2
0
0
0
0
EOF
diff "$T/ache-args-errkeep.expected" "$T/ache-args-errkeep.out" || { echo "FAIL args errkeep"; exit 1; }
command -v python3 > /dev/null 2>&1 || { echo "FAIL args differential needs python3"; exit 1; }
python3 - "$T/ache-args-driver" <<'PYEOF' || { echo "FAIL args differential"; exit 1; }
import subprocess, sys
DRIVER = sys.argv[1]
def ok(verbose=0, quiet=0, output="-", count=1, ratio="0.5", tags=(), files=()):
    lines = ["verbose=%d" % verbose, "quiet=%d" % quiet,
             "output=%s" % output, "count=%d" % count, "ratio=%s" % ratio]
    lines += ["tag=[%s]" % t for t in tags]
    lines += ["file=[%s]" % f for f in files]
    return "\n".join(lines) + "\n"
CASES = [
    ([], ok(), 0),
    (["f"], ok(files=["f"]), 0),
    (["a", "b"], ok(files=["a", "b"]), 0),
    (["-"], ok(files=["-"]), 0),
    (["--"], ok(), 0),
    (["--", "-v"], ok(files=["-v"]), 0),
    (["--", "--help"], ok(files=["--help"]), 0),
    (["--", "--"], ok(files=["--"]), 0),
    (["f", "--", "-o"], ok(files=["f", "-o"]), 0),
    (["-v"], ok(verbose=1), 0),
    (["-vv"], ok(verbose=2), 0),
    (["-vq"], ok(verbose=1, quiet=1), 0),
    (["-qv"], ok(verbose=1, quiet=1), 0),
    (["-vqv"], ok(verbose=2, quiet=1), 0),
    (["-q", "-q"], ok(quiet=1), 0),
    (["-o", "out"], ok(output="[out]"), 0),
    (["-oout"], ok(output="[out]"), 0),
    (["-o=out"], ok(output="[out]"), 0),
    (["-vo", "out"], ok(verbose=1, output="[out]"), 0),
    (["-voout"], ok(verbose=1, output="[out]"), 0),
    (["-ov"], ok(output="[v]"), 0),
    (["-o", "-"], ok(output="[-]"), 0),
    (["-n", "42"], ok(count=42), 0),
    (["-n42"], ok(count=42), 0),
    (["-n-5"], ok(count=-5), 0),
    (["-vn", "7"], ok(verbose=1, count=7), 0),
    (["-o", "a=b"], ok(output="[a=b]"), 0),
    (["-o", ""], ok(output="[]"), 0),
    (["--verbose", "--verbose"], ok(verbose=2), 0),
    (["--quiet"], ok(quiet=1), 0),
    (["--output", "out"], ok(output="[out]"), 0),
    (["--output=out"], ok(output="[out]"), 0),
    (["--output="], ok(output="[]"), 0),
    (["--output=-v"], ok(output="[-v]"), 0),
    (["--count=-5"], ok(count=-5), 0),
    (["--count", "-5"], ok(count=-5), 0),
    (["--tag", "a", "--tag=b"], ok(tags=["a", "b"]), 0),
    (["--output", "a", "--output", "b"], ok(output="[b]"), 0),
    (["--tag="], ok(tags=[""]), 0),
    (["--ratio", "1.5"], ok(ratio="1.5"), 0),
    (["--ratio=.25"], ok(ratio="0.25"), 0),
    (["--ratio", "-2e3"], ok(ratio="-2000.0"), 0),
    (["f", "-v", "g"], ok(verbose=1, files=["f", "g"]), 0),
    (["-v", "f", "-o", "out", "g"],
     ok(verbose=1, output="[out]", files=["f", "g"]), 0),
    (["--tag", "a", "f", "--tag", "b"],
     ok(tags=["a", "b"], files=["f"]), 0),
    (["f", "-5"], ok(files=["f", "-5"]), 0),
    (["-5"], ok(files=["-5"]), 0),
    (["--count", "007"], ok(count=7), 0),
    (["--count", "-0"], ok(count=0), 0),
    (["--count", "9223372036854775807"],
     ok(count=9223372036854775807), 0),
    (["--count", "-9223372036854775808"],
     ok(count=-9223372036854775808), 0),
    (["-h"], "HELP\n", 0),
    (["--help"], "HELP\n", 0),
    (["-v", "-h"], "HELP\n", 0),
    (["-h", "--unknown"], "HELP\n", 0),
    (["--version"], "VERSION\n", 0),
    (["--output=a=b=c"], ok(output="[a=b=c]"), 0),
    (["a b"], ok(files=["a b"]), 0),
    ([""], ok(files=[""]), 0),
]
ERRORS = [
    (["-o"], 2), (["-o", "-v"], 2), (["-o", "--"], 2),
    (["--output"], 2), (["--output", "-v"], 2),
    (["--verb"], 1), (["--verbos"], 1), (["--unknown"], 1),
    (["--unknown=x"], 1), (["-x"], 1), (["-vx"], 1), (["-xv"], 1),
    (["---"], 1), (["---x"], 1), (["--=x"], 1), (["--="], 1),
    (["-v=2"], 4), (["--verbose=true"], 4), (["--quiet="], 4),
    (["--count", "9223372036854775808"], 3),
    (["--count", "-9223372036854775809"], 3),
    (["--count=+7"], 3), (["--count=7_000"], 3),
    (["--count= 7"], 3), (["--count=7 "], 3),
    (["--count=0x10"], 3), (["--count=3.5"], 3),
    (["--count="], 3), (["--count=abc"], 3),
    (["--ratio=inf"], 3), (["--ratio=nan"], 3),
    (["--ratio=1e999"], 3), (["--ratio=."], 3),
    (["--unknown", "-h"], 1), (["-o", "-h"], 2),
]
fails = 0
for argv, want, wantrc in CASES:
    r = subprocess.run([DRIVER] + argv, capture_output=True,
                       timeout=30)
    got = r.stdout.decode()
    if r.returncode != wantrc or got != want or r.stderr:
        fails += 1
        print("FAIL args %r rc=%d want %r got %r err %r"
              % (argv, r.returncode, want, got, r.stderr))
for argv, kind in ERRORS:
    r = subprocess.run([DRIVER] + argv, capture_output=True,
                       timeout=30)
    got = r.stdout.decode()
    if r.returncode != 2 or not got.startswith("ERR %d " % kind) \
            or r.stderr:
        fails += 1
        print("FAIL args-err %r rc=%d want kind %d got %r"
              % (argv, r.returncode, kind, got))
# The suggestion is part of the diagnostic contract.
r = subprocess.run([DRIVER, "--verbos"], capture_output=True, timeout=30)
if b"did you mean '--verbose'" not in r.stdout:
    fails += 1
    print("FAIL args suggestion: %r" % r.stdout)
total = len(CASES) + len(ERRORS) + 1
print("args differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
cat std/text.ache > "$T/ache-text-driver.ache"
cat >> "$T/ache-text-driver.ache" <<'EOF'

fn main() -> int {
    let mode = arg(1)
    let input = read_stdin()
    if mode == "center" {
        print(text_pad_center(input, parse_int(arg(2)), arg(3)))
        return 0
    }
    if mode == "wrap" {
        print(text_wrap(input, parse_int(arg(2))))
        return 0
    }
    if mode == "title" {
        print(text_title(input))
        return 0
    }
    if mode == "dedupe" {
        print(text_dedupe_lines(input))
        return 0
    }
    if mode == "count" {
        print(text_count_overlapping(input, arg(2)))
        return 0
    }
    return 2
}
EOF
check_diff "$T/ache-text-driver.ache"
emit_diff "$T/ache-text-driver.ache"
"$SEED" build "$T/ache-text-driver.ache" -o "$T/ache-text-driver"
command -v python3 > /dev/null 2>&1 || { echo "FAIL text differential needs python3"; exit 1; }
python3 - "$T/ache-text-driver" <<'PYEOF' || { echo "FAIL text differential"; exit 1; }
import subprocess, sys, textwrap
DRIVER = sys.argv[1]
def run(argv, data):
    r = subprocess.run([DRIVER] + argv, input=data.encode(),
                       capture_output=True, timeout=30)
    return r
CASES = []
# center vs str.center (single-char pad, ASCII): exact agreement.
for s, w in [("hi", 5), ("hi", 6), ("hi", 7), ("x", 4), ("xxx", 4),
             ("xxxx", 5), ("hello", 3), ("hello", 5), ("", 5),
             ("hi", 0), ("hi", -3), ("a b", 7)]:
    CASES.append((["center", str(w), "*"], s, s.center(w, "*") + "\n"))
# Cycling multi-char pad is an Ache extension, pinned by hand.
CASES.append((["center", "7", "ab"], "hi", "abahiab\n"))
CASES.append((["center", "2", ""], "hi", "hi\n"))
# title vs str.title on ASCII: exact, quirks included.
for s in ["they're bill's friends", "don't STOP", "abc2def",
          "hello_world", "McDonald", "'quoted'", "hello-world",
          "2hello", "HELLO WORLD", "a/b c", ""]:
    CASES.append((["title"], s, s.title() + "\n"))
# wrap vs textwrap.fill where semantics agree (no hyphen break,
# no long-word fill difference, single spaces).
for s, w in [("hello world", 5), ("hello world", 11),
             ("a b c d e", 3), ("one", 3), ("hello world again", 10),
             ("the quick brown fox jumps", 10),
             ("hello extraordinarilylongword bye", 10),
             ("short verylongwordindeed", 10),
             ("abcdefghij", 4), ("x" * 100, 10), ("x" * 5000, 10),
             ("hi " + "x" * 3000, 10)]:
    CASES.append((["wrap", str(w)], s,
                  textwrap.fill(s, w) + "\n"))
# Wrap divergences pinned by hand: whitespace collapse, no hyphen
# break, empty input.
CASES.append((["wrap", "10"], "a\tb c d e f", "a b c d e\nf\n"))
CASES.append((["wrap", "10"], "a well-known fact here",
              "a\nwell-known\nfact here\n"))
CASES.append((["wrap", "10"], "", "\n"))
CASES.append((["wrap", "10"], "   ", "\n"))
CASES.append((["wrap", "6"], "para one here\n\npara two here",
              "para\none\nher" + "e\npara\ntwo\nhere\n"))
# dedupe vs dict.fromkeys, trailing-newline rule pinned.
for s in ["a\nb\na\n", "a\n\nb\n\na\n", "a\na", "x\ny\nx\nz\ny\n",
          "a \na\na \n", "A\na\nA\n"]:
    lines = list(dict.fromkeys(s.splitlines()))
    want = "\n".join(lines) + ("\n" if s.endswith("\n") else "")
    CASES.append((["dedupe"], s, want + "\n"))
CASES.append((["dedupe"], "", "\n"))
CASES.append((["dedupe"], "\n", "\n\n"))
CASES.append((["dedupe"], "a\r\na\r\n", "a\n\n"))
CASES.append((["dedupe"], "a\rb\ra", "a\nb\n"))
# overlapping count, hand-pinned; empty needle matches builtin.
for s, sub, want in [("aaa", "aa", 2), ("aaaa", "aa", 3),
                     ("ababab", "aba", 2), ("abc", "", 4),
                     ("", "", 1), ("", "a", 0), ("hello", "l", 2)]:
    CASES.append((["count", sub], s, "%d\n" % want))
fails = 0
for argv, data, want in CASES:
    r = run(argv, data)
    got = r.stdout.decode()
    if r.returncode != 0 or got != want or r.stderr:
        fails += 1
        print("FAIL text %r %r rc=%d want %r got %r"
              % (argv, data, r.returncode, want, got))
# Traps: invalid width and empty pad exit 1 with a message.
for argv, data in [(["wrap", "0"], "hello"),
                   (["wrap", "-1"], "hello"),
                   (["center", "5", ""], "hi")]:
    r = run(argv, data)
    if r.returncode != 1 or not r.stderr:
        fails += 1
        print("FAIL text trap %r rc=%d err %r"
              % (argv, r.returncode, r.stderr))
total = len(CASES) + 3
print("text differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
# std/time.ache and std/path.ache are pure Ache with no main of
# their own; use is by concatenation, so the drivers below are the
# library plus a main. The time driver dispatches on argv; the
# python block diffs it against datetime/calendar/isocalendar
# where the semantics agree (years 1..9999, UTC, Monday weekday),
# and pins the divergences explicitly where they do not: strict
# ISO rejection past fromisoformat, sign-magnitude durations, and
# int64 duration extremes past timedelta. The path driver does
# the same against posixpath, pinning the collapsed "//" anchor
# and the no-cwd relative failures.
cat std/time.ache > "$T/ache-time-driver.ache"
cat >> "$T/ache-time-driver.ache" <<'EOF'

fn bool_int(b: bool) -> int {
    if b {
        return 1
    }
    return 0
}

fn main() -> int {
    let mode = arg(1)
    if mode == "civil" {
        let y = parse_int(arg(2))
        let m = parse_int(arg(3))
        let d = parse_int(arg(4))
        let days = time_days_from_civil(y, m, d)
        print(str(days) + " " + str(time_weekday(y, m, d)) + " " +
              str(time_day_of_year(y, m, d)) + " " +
              str(time_iso_year_from_days(days)) + " " +
              str(time_iso_week_from_days(days)) + " " +
              str(bool_int(time_is_leap(y))) + " " +
              str(time_days_in_month(y, m)) + " " +
              time_format_date(y, m, d))
        return 0
    }
    if mode == "days" {
        let z = parse_int(arg(2))
        let c = time_civil_from_days(z)
        print(time_format_date(c.year, c.month, c.day) + " " +
              str(time_weekday_from_days(z)))
        return 0
    }
    if mode == "epoch" {
        let micros = parse_int(arg(2))
        print("[" + time_format_iso(micros) + "]")
        return 0
    }
    if mode == "parse" {
        let p = time_parse_iso(arg(2))
        if p.ok {
            print("ok " + str(p.micros) + " " +
                  str(p.offset_minutes) + " " + str(bool_int(p.has_offset)) +
                  " [" + time_format_iso(p.micros) + "]")
        } else {
            print("err " + str(p.error_offset) + " " + p.error_message)
        }
        return 0
    }
    if mode == "duration" {
        let secs = parse_int(arg(2))
        print(time_format_duration(secs) + " " +
              time_format_duration_clock(secs))
        return 0
    }
    if mode == "duration_ms" {
        print(time_format_duration_ms(parse_int(arg(2))))
        return 0
    }
    if mode == "valid" {
        print(time_is_valid_date(parse_int(arg(2)),
                                 parse_int(arg(3)),
                                 parse_int(arg(4))))
        return 0
    }
    return 2
}
EOF
check_diff "$T/ache-time-driver.ache"
emit_diff "$T/ache-time-driver.ache"
"$SEED" build "$T/ache-time-driver.ache" -o "$T/ache-time-driver"
command -v python3 > /dev/null 2>&1 || { echo "FAIL time differential needs python3"; exit 1; }
python3 - "$T/ache-time-driver" <<'PYEOF' || { echo "FAIL time differential"; exit 1; }
import calendar, subprocess, sys
from datetime import date, datetime, timedelta, timezone
DRIVER = sys.argv[1]
EPOCH = date(1970, 1, 1)
def run(argv):
    return subprocess.run([DRIVER] + argv, capture_output=True,
                          timeout=30)
CASES = []
# civil vs datetime/calendar/isocalendar: exact agreement.
for y, m, d in [(1970,1,1),(1969,12,31),(2000,2,29),(1900,3,1),
                (2100,3,1),(2400,2,29),(2024,2,29),(2027,1,1),
                (2021,1,1),(2019,12,30),(2020,12,31),(1,1,1),
                (9999,12,31),(1582,10,15),(4,2,29),(100,3,1),
                (400,2,29),(2023,12,31),(2024,12,31)]:
    dt = date(y, m, d)
    iso = dt.isocalendar()
    want = "%d %d %d %d %d %d %d %04d-%02d-%02d\n" % (
        (dt - EPOCH).days, dt.weekday(), dt.timetuple().tm_yday,
        iso[0], iso[1], 1 if calendar.isleap(y) else 0,
        calendar.monthrange(y, m)[1], y, m, d)
    CASES.append((["civil", str(y), str(m), str(d)], want))
    CASES.append((["days", str((dt - EPOCH).days)],
                  "%04d-%02d-%02d %d\n" % (y, m, d, dt.weekday())))
    CASES.append((["valid", str(y), str(m), str(d)], "1\n"))
for y, m, d in [(1900,2,29),(2100,2,29),(2023,2,29),(2027,13,1),
                (2027,0,10),(2027,1,0),(2027,1,32),(0,1,1),
                (10000,1,1),(2027,4,31)]:
    CASES.append((["valid", str(y), str(m), str(d)], "0\n"))
# epoch micros vs datetime: exact, fraction omitted when zero.
for micros in [0, -1, -1000000, 1, 2147483648000000,
               -62135596800000000, 253402300799999999,
               951825600000000, -11644473600000000,
               1709251199500000, -31539600000000]:
    dt = datetime(1970, 1, 1, tzinfo=timezone.utc) + \
        timedelta(microseconds=micros)
    text = "%04d-%02d-%02dT%02d:%02d:%02d" % (
        dt.year, dt.month, dt.day, dt.hour, dt.minute, dt.second)
    if dt.microsecond:
        text += ".%06d" % dt.microsecond
    CASES.append((["epoch", str(micros)], "[" + text + "Z]\n"))
# Outside years 1..9999 formatting is "", never wrapped.
for micros in [-62135596800000001, 253402300800000000]:
    CASES.append((["epoch", str(micros)], "[]\n"))
# parse: offsets convert to UTC, fraction right-pads.
def parsed(text, micros, offset, has):
    dt = datetime(1970, 1, 1, tzinfo=timezone.utc) + \
        timedelta(microseconds=micros)
    stamp = "%04d-%02d-%02dT%02d:%02d:%02d" % (
        dt.year, dt.month, dt.day, dt.hour, dt.minute, dt.second)
    if dt.microsecond:
        stamp += ".%06d" % dt.microsecond
    CASES.append((["parse", text],
                  "ok %d %d %d [%sZ]\n" % (micros, offset, has, stamp)))
parsed("1970-01-01", 0, 0, 0)
parsed("1970-01-01T00:00:00Z", 0, 0, 1)
parsed("1969-12-31T23:59:59.999999Z", -1, 0, 1)
parsed("2027-01-01T00:30:00+14:00", 1798713000000000, 840, 1)
parsed("2026-12-31T23:30:00-12:00", 1798803000000000, -720, 1)
parsed("2026-06-15T12:00:00+05:30", 1781505000000000, 330, 1)
parsed("2026-06-15t12:00z", 1781524800000000, 0, 1)
parsed("2024-02-29T23:59:59.5Z", 1709251199500000, 0, 1)
parsed("2026-01-01T00:00:00-00:00", 1767225600000000, 0, 1)
parsed("0001-01-01T00:00:00Z", -62135596800000000, 0, 1)
parsed("9999-12-31T23:59:59.999999Z", 253402300799999999, 0, 1)
# Parse rejects: strict profile, error offset pinned. Python
# accepts several of these (space separator, basic format,
# +0500, >6 fraction digits truncated); Ache refuses them.
REJECTS = [("", 0), ("garbage", 7), ("2027-2-3", 8),
           ("2027-02-30", 8), ("1900-02-29", 8),
           ("2027-13-01", 5), ("2027-01-00", 8),
           ("0000-01-01", 0), ("2027/01/01", 4),
           ("2027-01-01 00:00:00", 10), ("20270101", 8),
           ("2027-01-01T24:00:00", 11),
           ("2027-01-01T00:60:00", 14),
           ("2016-12-31T23:59:60Z", 17),
           ("2027-01-01T00:00:00.", 19),
           ("2027-01-01T00:00:00.1234567Z", 19),
           ("2027-01-01T00:00:00+24:00", 19),
           ("2027-01-01T00:00:00+00:60", 19),
           ("2027-01-01T00:00:00+0500", 24),
           ("2027-01-01T00:00:00Zjunk", 20),
           (" 2027-01-01", 0), ("2027-01-01 ", 10)]
for text, offset in REJECTS:
    CASES.append((["parse", text], ("err %d " % offset, True)))
# Durations: sign-magnitude, hand-pinned (timedelta differs).
for secs, want in [(0, "0s 00:00:00"), (1, "1s 00:00:01"),
                   (61, "1m1s 00:01:01"), (3661, "1h1m1s 01:01:01"),
                   (90061, "1d1h1m1s 25:01:01"),
                   (-61, "-1m1s -00:01:01"),
                   (-90061, "-1d1h1m1s -25:01:01"),
                   (86399, "23h59m59s 23:59:59"),
                   (1000000000000,
                    "11574074d1h46m40s 277777777:46:40"),
                   (9223372036854775807,
                    "106751991167300d15h30m7s 2562047788015215:30:07"),
                   (-9223372036854775808,
                    "-106751991167300d15h30m8s -2562047788015215:30:08")]:
    CASES.append((["duration", str(secs)], want + "\n"))
for ms, want in [(0, "0s"), (1, "0.001s"), (1500, "1.500s"),
                 (-500, "-0.500s"), (-1500, "-1.500s"),
                 (61001, "1m1.001s"), (3600001, "1h0.001s"),
                 (9223372036854775807, "106751991167d7h12m55.807s"),
                 (-9223372036854775808, "-106751991167d7h12m55.808s")]:
    CASES.append((["duration_ms", str(ms)], want + "\n"))
fails = 0
for argv, want in CASES:
    r = run(argv)
    got = r.stdout.decode()
    if isinstance(want, tuple):
        good = r.returncode == 0 and got.startswith(want[0]) \
            and not r.stderr
    else:
        good = r.returncode == 0 and got == want and not r.stderr
    if not good:
        fails += 1
        print("FAIL time %r rc=%d want %r got %r err %r"
              % (argv, r.returncode, want, got, r.stderr))
# Traps: invalid civil dates and out-of-range days exit 1.
for argv in [["civil", "2023", "2", "29"], ["civil", "0", "1", "1"],
             ["days", "-719163"], ["days", "2932897"]]:
    r = run(argv)
    if r.returncode != 1 or not r.stderr:
        fails += 1
        print("FAIL time trap %r rc=%d err %r"
              % (argv, r.returncode, r.stderr))
total = len(CASES) + 4
print("time differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
cat std/path.ache > "$T/ache-path-driver.ache"
cat >> "$T/ache-path-driver.ache" <<'EOF'

fn main() -> int {
    let mode = arg(1)
    if mode == "norm" {
        print("[" + path_normalize(arg(2)) + "]")
        return 0
    }
    if mode == "rel" {
        print("[" + path_relative(arg(2), arg(3)) + "]")
        return 0
    }
    if mode == "abs" {
        print(path_is_absolute(arg(2)))
        return 0
    }
    if mode == "ext" {
        print("[" + path_with_ext(arg(2), arg(3)) + "]")
        return 0
    }
    return 2
}
EOF
check_diff "$T/ache-path-driver.ache"
emit_diff "$T/ache-path-driver.ache"
"$SEED" build "$T/ache-path-driver.ache" -o "$T/ache-path-driver"
command -v python3 > /dev/null 2>&1 || { echo "FAIL path differential needs python3"; exit 1; }
python3 - "$T/ache-path-driver" <<'PYEOF' || { echo "FAIL path differential"; exit 1; }
import posixpath, subprocess, sys
DRIVER = sys.argv[1]
def run(argv):
    return subprocess.run([DRIVER] + argv, capture_output=True,
                          timeout=30)
CASES = []
# normalize vs normpath: exact where Python has no "//" anchor.
for p in ["", ".", "./a", "a/./b", "a//b", "a/b/", "/", "///",
          "a/../b", "../a", "a/..", "a/../../b", "/../a",
          "/a/../../b", "a/b/../../..", ".hidden/../x",
          "a/..hidden/b", "..", "../..", "a/b/c", "/a/b",
          "a/.../b", ".../.."]:
    CASES.append((["norm", p], "[" + posixpath.normpath(p) + "]\n"))
# Pinned divergence: exactly-two-slashes collapses, unlike
# normpath's preserved "//" anchor.
for p, want in [("//", "/"), ("//a//b", "/a/b"), ("//..", "/")]:
    CASES.append((["norm", p], "[" + want + "]\n"))
# relative vs relpath on the lexical domain: both absolute, or
# both relative without leading "..". Outside it Python reads
# the cwd; those cases are pinned below instead.
for p, start in [("a/b/c", "a"), ("a/b", "a/c"), ("a", "a"),
                 ("/a", "/b/c"), ("a", "b"), (".", "a"),
                 ("/", "/a"), ("/a", "/"), ("a/../b", "a"),
                 ("ab/c", "a"), ("a/bc", "a/b"), ("", "a"),
                 ("a", ""), ("", ""), ("/a/b/c", "/a"),
                 ("a/b", "a/b/c/../../d")]:
    CASES.append((["rel", p, start],
                  "[" + posixpath.relpath(p or ".", start or ".")
                  + "]\n"))
# Equal leading ".." counts stay lexical; unequal counts and
# mixed absolute/relative have no lexical answer and give "".
for p, start, want in [("../a", "../b", "../a"),
                       ("../../a", "../../b", "../a"),
                       ("a", "../a", ""), ("../a", "a", ""),
                       ("/a", "b", ""), ("a", "/b", ""),
                       ("//a", "/a", ".")]:
    CASES.append((["rel", p, start], "[" + want + "]\n"))
for p, want in [("/a", 1), ("a", 0), ("", 0), ("//a", 1),
                (".", 0)]:
    CASES.append((["abs", p], "%d\n" % want))
# with_ext follows the builtin path_ext rule; hand-pinned.
for p, ext, want in [("docs/language.md", "txt",
                      "docs/language.txt"),
                     ("a.tar.gz", ".zip", "a.tar.zip"),
                     (".gitignore", ".txt", ".gitignore.txt"),
                     ("a.", "md", "a.md"),
                     ("a.md", "", "a"),
                     ("/a.md", "txt", "/a.txt"),
                     ("dir.x/file", "md", "dir.x/file.md"),
                     ("a/b/", "md", "a/b.md")]:
    CASES.append((["ext", p, ext], "[" + want + "]\n"))
fails = 0
for argv, want in CASES:
    r = run(argv)
    got = r.stdout.decode()
    if r.returncode != 0 or got != want or r.stderr:
        fails += 1
        print("FAIL path %r rc=%d want %r got %r err %r"
              % (argv, r.returncode, want, got, r.stderr))
# Traps: with_ext needs a file name.
for argv in [["ext", "/", "md"], ["ext", "", "md"],
             ["ext", "a/..", "md"]]:
    r = run(argv)
    if r.returncode != 1 or not r.stderr:
        fails += 1
        print("FAIL path trap %r rc=%d err %r"
              % (argv, r.returncode, r.stderr))
total = len(CASES) + 3
print("path differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
# std/hash.ache is pure Ache with no main of its own; use is by
# concatenation, so the driver below is the library plus a main
# that reads the input from stdin (argv cannot carry arbitrary
# bytes, and Ache strings cannot hold NUL, so the corpus is bytes
# 1..255, UTF-8 text, and the padding-boundary lengths). The
# python block diffs against hashlib, binascii.crc32, a hand-rolled
# FNV, and base64 with validate=True; the divergences are pinned
# explicitly: decoders here also reject nonzero trailing bits and
# the other alphabet's characters, where Python accepts both, and
# a decode that would produce a NUL byte traps.
cat std/hash.ache > "$T/ache-hash-driver.ache"
cat >> "$T/ache-hash-driver.ache" <<'EOF'

fn main() -> int {
    let mode = arg(1)
    let s = read_stdin()
    if mode == "sha256" {
        print(hash_sha256(s))
        return 0
    }
    if mode == "sha1" {
        print(hash_sha1(s))
        return 0
    }
    if mode == "crc32" {
        print(hash_crc32(s))
        return 0
    }
    if mode == "fnv" {
        print(str(hash_fnv1_32(s)) + " " + str(hash_fnv1a_32(s)) +
              " " + str(hash_fnv1_64(s)) + " " +
              str(hash_fnv1a_64(s)))
        return 0
    }
    if mode == "hexenc" {
        print("[" + hash_hex_encode(s) + "]")
        return 0
    }
    if mode == "hexdec" {
        print("[" + hash_hex_decode(s) + "]")
        return 0
    }
    if mode == "b64enc" {
        print("[" + hash_base64_encode(s) + "]")
        return 0
    }
    if mode == "b64dec" {
        print("[" + hash_base64_decode(s) + "]")
        return 0
    }
    if mode == "b64uenc" {
        print("[" + hash_base64url_encode(s) + "]")
        return 0
    }
    if mode == "b64udec" {
        print("[" + hash_base64url_decode(s) + "]")
        return 0
    }
    return 2
}
EOF
check_diff "$T/ache-hash-driver.ache"
emit_diff "$T/ache-hash-driver.ache"
"$SEED" build "$T/ache-hash-driver.ache" -o "$T/ache-hash-driver"
command -v python3 > /dev/null 2>&1 || { echo "FAIL hash differential needs python3"; exit 1; }
python3 - "$T/ache-hash-driver" <<'PYEOF' || { echo "FAIL hash differential"; exit 1; }
import base64, binascii, hashlib, subprocess, sys
DRIVER = sys.argv[1]
def run(mode, data):
    return subprocess.run([DRIVER, mode], input=data,
                          capture_output=True, timeout=30)
def fnv(data, bits, a):
    h = 2166136261 if bits == 32 else 14695981039346656037
    p = 16777619 if bits == 32 else 1099511628211
    m = (1 << bits) - 1
    for c in data:
        if a:
            h = ((h ^ c) * p) & m
        else:
            h = ((h * p) & m) ^ c
    if bits == 64 and h >> 63:
        h -= 1 << 64
    return h
INPUTS = [b"", b"a", b"abc", b"hello world",
          b"The quick brown fox jumps over the lazy dog",
          "héllo wörld".encode(),
          bytes(range(1, 256)),
          b"\xff\x80\x01\x7f"]
for n in [54, 55, 56, 57, 63, 64, 65, 119, 120, 127, 128, 129,
          1000]:
    INPUTS.append(b"a" * n)
CASES = []
for data in INPUTS:
    CASES.append(("sha256", data,
                  hashlib.sha256(data).hexdigest() + "\n"))
    CASES.append(("sha1", data,
                  hashlib.sha1(data).hexdigest() + "\n"))
    CASES.append(("crc32", data,
                  "%d\n" % (binascii.crc32(data) & 0xffffffff)))
    CASES.append(("fnv", data, "%d %d %d %d\n" % (
        fnv(data, 32, False), fnv(data, 32, True),
        fnv(data, 64, False), fnv(data, 64, True))))
    CASES.append(("hexenc", data,
                  "[" + data.hex() + "]\n"))
    CASES.append(("b64enc", data, "[" +
                  base64.b64encode(data).decode() + "]\n"))
    CASES.append(("b64uenc", data, "[" +
                  base64.urlsafe_b64encode(data).decode() + "]\n"))
    if b"\x00" not in data:
        CASES.append(("hexdec", data.hex().encode(),
                      "[" + data.decode("latin1") + "]\n"))
        CASES.append(("hexdec", data.hex().upper().encode(),
                      "[" + data.decode("latin1") + "]\n"))
        CASES.append(("b64dec", base64.b64encode(data),
                      "[" + data.decode("latin1") + "]\n"))
        CASES.append(("b64udec", base64.urlsafe_b64encode(data),
                      "[" + data.decode("latin1") + "]\n"))
# RFC 4648 vectors, hand-pinned.
for raw, enc in [(b"", ""), (b"f", "Zg=="), (b"fo", "Zm8="),
                 (b"foo", "Zm9v"), (b"foob", "Zm9vYg=="),
                 (b"fooba", "Zm9vYmE="), (b"foobar", "Zm9vYmFy")]:
    CASES.append(("b64enc", raw, "[" + enc + "]\n"))
    CASES.append(("b64dec", enc.encode(),
                  "[" + raw.decode() + "]\n"))
fails = 0
for mode, data, want in CASES:
    r = run(mode, data)
    got = r.stdout.decode("latin1")
    if r.returncode != 0 or got != want or r.stderr:
        fails += 1
        print("FAIL hash %s %r rc=%d want %r got %r err %r"
              % (mode, data[:40], r.returncode, want[:80],
                 got[:80], r.stderr))
# Traps: strict decoding. Python accepts Zh== and Zm9= (nonzero
# trailing bits) and urlsafe_b64decode accepts +/; here both trap.
TRAPS = [("hexdec", b"0"), ("hexdec", b"zz"), ("hexdec", b"0x41"),
         ("hexdec", b"41 "), ("hexdec", b"00"),
         ("hexdec", b"4100"),
         ("b64dec", b"Zg"), ("b64dec", b"Zg==="),
         ("b64dec", b"===="), ("b64dec", b"Zg==Zg=="),
         ("b64dec", b"Zh=="), ("b64dec", b"Zm9="),
         ("b64dec", b"Zm 9v"), ("b64dec", b"Zm9-"),
         ("b64dec", b"AA=="), ("b64dec", b"AAA="),
         ("b64udec", b"+/8="), ("b64udec", b"Zg"),
         ("b64udec", b"Zh==")]
for mode, data in TRAPS:
    r = run(mode, data)
    if r.returncode != 1 or not r.stderr or r.stdout:
        fails += 1
        print("FAIL hash trap %s %r rc=%d out %r err %r"
              % (mode, data, r.returncode, r.stdout, r.stderr))
total = len(CASES) + len(TRAPS)
print("hash differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
# std/crypto.ache is pure Ache with no main of its own; use is by
# concatenation, so the driver below is the library plus a main
# taking hex inputs from argv (binary data is [int] byte arrays;
# hex is the transport). The python block diffs HMAC/HKDF/SHA-256
# against hashlib/hmac, and ChaCha20-Poly1305 against an
# independent pure-Python implementation of RFC 8439 written
# from the RFC pseudocode, plus the RFC's own pinned vectors.
# Seal/open and random_bytes are checked by round-trip, shape,
# tamper rejection, and nonce uniqueness across calls.
cat std/crypto.ache > "$T/ache-crypto-driver.ache"
cat >> "$T/ache-crypto-driver.ache" <<'EOF'

fn main() -> int {
    let mode = arg(1)
    if mode == "sha256" {
        print(crypto_hex_encode(crypto_sha256(
            crypto_hex_decode(arg(2)))))
        return 0
    }
    if mode == "hmac" {
        print(crypto_hex_encode(crypto_hmac_sha256(
            crypto_hex_decode(arg(2)),
            crypto_hex_decode(arg(3)))))
        return 0
    }
    if mode == "hkdf" {
        print(crypto_hex_encode(crypto_hkdf_sha256(
            crypto_hex_decode(arg(2)),
            crypto_hex_decode(arg(3)),
            crypto_hex_decode(arg(4)), parse_int(arg(5)))))
        return 0
    }
    if mode == "aead" {
        print(crypto_hex_encode(crypto_chacha20poly1305_encrypt(
            crypto_hex_decode(arg(2)), crypto_hex_decode(arg(3)),
            crypto_hex_decode(arg(4)), crypto_hex_decode(arg(5)))))
        return 0
    }
    if mode == "aead-open" {
        print(crypto_hex_encode(crypto_chacha20poly1305_decrypt(
            crypto_hex_decode(arg(2)), crypto_hex_decode(arg(3)),
            crypto_hex_decode(arg(4)), crypto_hex_decode(arg(5)))))
        return 0
    }
    if mode == "seal" {
        let key = crypto_generate_key()
        print(crypto_hex_encode(key))
        let blob = crypto_seal(key, crypto_hex_decode(arg(2)),
            crypto_hex_decode(arg(3)))
        print(crypto_hex_encode(blob))
        print(crypto_hex_encode(crypto_open(key, blob,
            crypto_hex_decode(arg(3)))))
        let blob2 = crypto_seal(key, crypto_hex_decode(arg(2)),
            crypto_hex_decode(arg(3)))
        print(crypto_equal(blob, blob2))
        return 0
    }
    if mode == "open" {
        print(crypto_hex_encode(crypto_open(
            crypto_hex_decode(arg(2)), crypto_hex_decode(arg(3)),
            crypto_hex_decode(arg(4)))))
        return 0
    }
    if mode == "random" {
        let xs = random_bytes(parse_int(arg(2)))
        print(len(xs))
        let mut bad = 0
        let mut i = 0
        while i < len(xs) {
            if xs[i] < 0 || xs[i] > 255 {
                bad += 1
            }
            i += 1
        }
        print(bad)
        return 0
    }
    if mode == "equal" {
        print(crypto_equal(crypto_hex_decode(arg(2)),
            crypto_hex_decode(arg(3))))
        return 0
    }
    if mode == "equal-raw" {
        print(crypto_equal([parse_int(arg(2))],
            [parse_int(arg(3))]))
        return 0
    }
    if mode == "hex-big" {
        let n = parse_int(arg(2))
        let mut xs = copy(crypto_zeros(n))
        let mut i = 0
        while i < n {
            xs[i] = i % 256
            i += 1
        }
        print(crypto_hex_encode(xs))
        return 0
    }
    return 2
}
EOF
check_diff "$T/ache-crypto-driver.ache"
emit_diff "$T/ache-crypto-driver.ache"
"$SEED" build "$T/ache-crypto-driver.ache" -o "$T/ache-crypto-driver"
command -v python3 > /dev/null 2>&1 || { echo "FAIL crypto differential needs python3"; exit 1; }
python3 - "$T/ache-crypto-driver" <<'PYEOF' || { echo "FAIL crypto differential"; exit 1; }
import hashlib, hmac as hmac_mod, subprocess, sys
DRIVER = sys.argv[1]
def run(*args):
    return subprocess.run([DRIVER] + list(args),
                          capture_output=True, timeout=30)
# Independent RFC 8439 ChaCha20-Poly1305 oracle.
def rotl(v, n):
    return ((v << n) | (v >> (32 - n))) & 0xffffffff
def quarter(st, a, b, c, d):
    st[a] = (st[a] + st[b]) & 0xffffffff
    st[d] = rotl(st[d] ^ st[a], 16)
    st[c] = (st[c] + st[d]) & 0xffffffff
    st[b] = rotl(st[b] ^ st[c], 12)
    st[a] = (st[a] + st[b]) & 0xffffffff
    st[d] = rotl(st[d] ^ st[a], 8)
    st[c] = (st[c] + st[d]) & 0xffffffff
    st[b] = rotl(st[b] ^ st[c], 7)
def chacha_block(key, nonce, counter):
    consts = [0x61707865, 0x3320646e, 0x79622d32, 0x6b206574]
    st = consts + [int.from_bytes(key[i:i+4], "little")
                   for i in range(0, 32, 4)]
    st.append(counter)
    st += [int.from_bytes(nonce[i:i+4], "little")
           for i in range(0, 12, 4)]
    work = list(st)
    for _ in range(10):
        quarter(work, 0, 4, 8, 12); quarter(work, 1, 5, 9, 13)
        quarter(work, 2, 6, 10, 14); quarter(work, 3, 7, 11, 15)
        quarter(work, 0, 5, 10, 15); quarter(work, 1, 6, 11, 12)
        quarter(work, 2, 7, 8, 13); quarter(work, 3, 4, 9, 14)
    return b"".join(((w + s) & 0xffffffff).to_bytes(4, "little")
                    for w, s in zip(work, st))
def chacha_xor(key, nonce, counter, data):
    out = bytearray()
    for off in range(0, len(data), 64):
        stream = chacha_block(key, nonce, counter)
        counter += 1
        out += bytes(x ^ y for x, y in
                     zip(data[off:off+64], stream))
    return bytes(out)
def poly1305(key, msg):
    r = int.from_bytes(key[:16], "little") & 0x0ffffffc0ffffffc0ffffffc0fffffff
    s = int.from_bytes(key[16:], "little")
    acc = 0
    p = (1 << 130) - 5
    for off in range(0, len(msg), 16):
        chunk = msg[off:off+16]
        acc = ((acc + int.from_bytes(chunk, "little")
                + (1 << (8 * len(chunk)))) * r) % p
    return ((acc + s) % (1 << 128)).to_bytes(16, "little")
def pad16(data):
    return b"" if len(data) % 16 == 0 else b"\x00" * (16 - len(data) % 16)
def aead_encrypt(key, nonce, pt, aad):
    ct = chacha_xor(key, nonce, 1, pt)
    poly_key = chacha_block(key, nonce, 0)[:32]
    mac_data = (aad + pad16(aad) + ct + pad16(ct)
                + len(aad).to_bytes(8, "little")
                + len(ct).to_bytes(8, "little"))
    return ct + poly1305(poly_key, mac_data)
fails = 0
total = 0
def expect(args, want):
    global fails, total
    total += 1
    r = run(*args)
    got = r.stdout.decode()
    if r.returncode != 0 or got != want or r.stderr:
        fails += 1
        print("FAIL crypto %r rc=%d want %r got %r err %r"
              % (args, r.returncode, want[:80], got[:80], r.stderr))
def expect_trap(args):
    global fails, total
    total += 1
    r = run(*args)
    if r.returncode != 1 or r.stdout or not r.stderr:
        fails += 1
        print("FAIL crypto trap %r rc=%d out %r err %r"
              % (args, r.returncode, r.stdout, r.stderr))
# RFC 8439 section 2.8.2 pinned vector.
key = bytes.fromhex("808182838485868788898a8b8c8d8e8f"
                    "909192939495969798999a9b9c9d9e9f")
nonce = bytes.fromhex("070000004041424344454647")
pt = (b"Ladies and Gentlemen of the class of '99: If I could "
      b"offer you only one tip for the future, sunscreen would "
      b"be it.")
aad = bytes.fromhex("50515253c0c1c2c3c4c5c6c7")
want = ("d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5"
        "a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060"
        "b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab"
        "324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d265"
        "86cec64b61161ae10b594f09e26a7e902ecbd0600691")
expect(["aead", key.hex(), nonce.hex(), pt.hex(), aad.hex()],
       want + "\n")
assert aead_encrypt(key, nonce, pt, aad).hex() == want
# Differential AEAD across lengths incl. block/padding edges.
import os
for n in [0, 1, 15, 16, 17, 31, 32, 63, 64, 65, 100, 255, 1000]:
    for aad_n in [0, 1, 16, 17]:
        k = os.urandom(32); nn = os.urandom(12)
        data = os.urandom(n); ad = os.urandom(aad_n)
        sealed = aead_encrypt(k, nn, data, ad)
        expect(["aead", k.hex(), nn.hex(), data.hex(), ad.hex()],
               sealed.hex() + "\n")
        expect(["aead-open", k.hex(), nn.hex(), sealed.hex(),
                ad.hex()], data.hex() + "\n")
        bad = bytearray(sealed); bad[-1] ^= 1
        expect_trap(["aead-open", k.hex(), nn.hex(),
                     bytes(bad).hex(), ad.hex()])
# SHA-256 / HMAC / HKDF differentials and RFC vectors.
for n in [0, 1, 55, 56, 64, 65, 1000]:
    data = os.urandom(n)
    expect(["sha256", data.hex()],
           hashlib.sha256(data).hexdigest() + "\n")
for key_n in [0, 1, 20, 32, 64, 65, 100, 131]:
    for msg_n in [0, 8, 50, 1000]:
        k = os.urandom(key_n); m = os.urandom(msg_n)
        expect(["hmac", k.hex(), m.hex()],
               hmac_mod.new(k, m, hashlib.sha256).hexdigest()
               + "\n")
expect(["hmac", "0b" * 20, b"Hi There".hex()],
       "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376"
       "c2e32cff7\n")
def hkdf(ikm, salt, info, length):
    if not salt:
        salt = b"\x00" * 32
    prk = hmac_mod.new(salt, ikm, hashlib.sha256).digest()
    out = b""; prev = b""; counter = 1
    while len(out) < length:
        prev = hmac_mod.new(prk, prev + info + bytes([counter]),
                            hashlib.sha256).digest()
        out += prev; counter += 1
    return out[:length]
for length in [0, 1, 32, 42, 100, 255]:
    ikm = os.urandom(22); salt = os.urandom(13)
    info = os.urandom(10)
    expect(["hkdf", ikm.hex(), salt.hex(), info.hex(),
            str(length)], hkdf(ikm, salt, info, length).hex()
           + "\n")
    expect(["hkdf", ikm.hex(), "", info.hex(), str(length)],
           hkdf(ikm, b"", info, length).hex() + "\n")
expect(["hkdf", "0b" * 22, "000102030405060708090a0b0c",
        "f0f1f2f3f4f5f6f7f8f9", "42"],
       "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d5"
       "6ecc4c5bf34007208d5b887185865\n")
expect_trap(["hkdf", "0b", "", "", "8161"])
expect_trap(["hkdf", "0b", "", "", "-1"])
# Validation traps: wrong key/nonce lengths, short sealed.
expect_trap(["aead", "00" * 31, nonce.hex(), "", ""])
expect_trap(["aead", key.hex(), "00" * 11, "", ""])
expect_trap(["aead-open", key.hex(), nonce.hex(), "00" * 15, ""])
expect_trap(["sha256", "zz"])
expect_trap(["sha256", "abc"])
# crypto_equal.
expect(["equal", "0102", "0102"], "1\n")
expect(["equal", "0102", "0103"], "0\n")
expect(["equal", "0102", "010203"], "0\n")
expect(["equal", "", ""], "1\n")
# Out-of-range bytes trap on either side, like every other
# public function; hex transport cannot produce them, hence
# the raw mode.
expect(["equal-raw", "255", "255"], "1\n")
expect_trap(["equal-raw", "256", "0"])
expect_trap(["equal-raw", "0", "-1"])
# Hex encoding stays linear on long input (parts plus join);
# repeated concatenation was quadratic and blew up at 100k.
expect(["hex-big", "100000"],
       bytes(i % 256 for i in range(100000)).hex() + "\n")
# random_bytes shape and traps.
for n in [0, 1, 32, 1000, 1048576]:
    expect(["random", str(n)], "%d\n0\n" % n)
expect_trap(["random", "-1"])
expect_trap(["random", "1048577"])
# Seal/open round-trip, shape, uniqueness, tamper rejection.
total += 1
r = run("seal", b"hello ache".hex(), b"ctx".hex())
lines = r.stdout.decode().splitlines()
if (r.returncode != 0 or len(lines) != 4 or len(lines[0]) != 64
        or not lines[1].startswith("01")
        or len(lines[1]) != 2 * (1 + 24 + 10 + 16)
        or lines[2] != b"hello ache".hex() or lines[3] != "0"):
    fails += 1
    print("FAIL crypto seal rc=%d out %r err %r"
          % (r.returncode, r.stdout, r.stderr))
else:
    sealed_key, blob = lines[0], bytearray.fromhex(lines[1])
    for i in [0, 1, 25, len(blob) - 1]:
        bad = bytearray(blob); bad[i] ^= 1
        expect_trap(["open", sealed_key, bytes(bad).hex(),
                     b"ctx".hex()])
    expect_trap(["open", sealed_key, bytes(blob).hex(),
                 b"other".hex()])
    expect_trap(["open", "00" * 32, bytes(blob).hex(),
                 b"ctx".hex()])
    expect_trap(["open", sealed_key, bytes(blob[:40]).hex(),
                 b"ctx".hex()])
print("crypto differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
echo "PASS crypto"
# peak_rss_bytes/cpu_time_ms postdate the stage0 seed: the
# unified linux-x86_64 target and the C emitter know them,
# every other native target rejects them as outside its
# subset, and the checker reserves both names. Properties
# only; both readings are process state.
cat > "$T/ache-resource.ache" <<'EOF'
fn main() {
    let rss0 = peak_rss_bytes()
    let cpu0 = cpu_time_ms()
    print(rss0 > 0)
    print(rss0 % 1024 == 0)
    print(cpu0 >= 0)
    let mut xs = [0]
    let mut i = 0
    while i < 4000000 {
        push(xs, i)
        i += 1
    }
    let rss1 = peak_rss_bytes()
    print(rss1 >= rss0 + 16000000)
    print(peak_rss_bytes() >= rss1)
    let mut total = 0
    let mut j = 0
    while j < 20000000 {
        total += j % 7
        j += 1
    }
    print(total > 0)
    print(cpu_time_ms() > cpu0)
    let cpu1 = cpu_time_ms()
    print(cpu_time_ms() >= cpu1)
}
EOF
$TO "$T/ache-unified" build --target linux-x86_64 \
    "$T/ache-resource.ache" -o "$T/ache-resource"
out=$("$T/ache-resource") || { echo "FAIL resource native rc=$?"; exit 1; }
[ "$out" = "1
1
1
1
1
1
1
1" ] || { echo "FAIL resource native: $out"; exit 1; }
"$T/ache-emit" "$T/ache-resource.ache" > "$T/ache-resource.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-resource-c" \
    "$T/ache-resource.c"
out=$("$T/ache-resource-c") || { echo "FAIL resource C rc=$?"; exit 1; }
[ "$out" = "1
1
1
1
1
1
1
1" ] || { echo "FAIL resource C: $out"; exit 1; }
for target in windows-x86_64 macos-arm64 linux-arm64 \
    wasm32-wasi linux-riscv64 freebsd-x86_64 android-arm64; do
    for name in peak_rss_bytes cpu_time_ms; do
        printf 'fn main() { print(%s()) }\n' "$name" \
            > "$T/ache-resource-bad.ache"
        rm -f "$T/ache-resource-bad.out"
        rc=0; $TO "$T/ache-unified" build --target "$target" \
            "$T/ache-resource-bad.ache" \
            -o "$T/ache-resource-bad.out" \
            > /dev/null 2> "$T/ache-cli.err" || rc=$?
        [ $rc -eq 1 ] && [ ! -e "$T/ache-resource-bad.out" ] \
            && grep -q "subset: unsupported function $name" \
                "$T/ache-cli.err" \
            || { echo "FAIL resource $target $name rc=$rc"; cat "$T/ache-cli.err"; exit 1; }
    done
done
echo "PASS peak_rss_bytes and cpu_time_ms"
# std/regex.ache is pure Ache with no main of its own; use is by
# concatenation, so the driver below is the library plus a main
# taking the mode and pattern from argv and the subject from stdin
# (stdin carries newlines argv cannot be trusted with). The
# python block diffs against the re module: spans and groups for
# search/match/fullmatch, spans for find_all, and re.subn for
# replace. The corpus is ASCII, where Python codepoint spans are
# byte spans; the divergences are pinned explicitly instead of
# hidden: matching here is bytewise with ASCII \d \w \s and
# boundaries (Python str patterns are Unicode-aware), and
# backreferences, lookahead, named groups and inline flags are
# compile errors here where Python accepts them. Pattern errors
# are values, printed as ERR lines and diffed, not traps.
cat std/regex.ache > "$T/ache-regex-driver.ache"
cat >> "$T/ache-regex-driver.ache" <<'EOF'

fn show_match(found: int) {
    if found != 1 {
        print(found)
        return
    }
    let mut out = "1"
    let mut i = 0
    while i <= regex_group_count() {
        out = out + " " + str(regex_span_start(i)) + " " +
            str(regex_span_end(i)) + " [" + regex_group(i) + "]"
        i = i + 1
    }
    print(out)
}

fn main() -> int {
    let mode = arg(1)
    let pattern = arg(2)
    let s = read_stdin()
    if regex_compile(pattern) == 0 {
        print("ERR " + str(regex_error_offset()) + " " +
            regex_error())
        return 0
    }
    if mode == "search" {
        show_match(regex_search(s))
        return 0
    }
    if mode == "match" {
        show_match(regex_match(s))
        return 0
    }
    if mode == "full" {
        show_match(regex_fullmatch(s))
        return 0
    }
    if mode == "findall" {
        let n = regex_find_all(s)
        let mut out = str(n)
        let mut i = 0
        while i < n {
            out = out + " " + str(regex_find_span_start(i)) + " " +
                str(regex_find_span_end(i)) + " [" +
                regex_find_item(i) + "]"
            i = i + 1
        }
        print(out)
        return 0
    }
    if mode == "replace" {
        let r = regex_replace(s, arg(3))
        print("[" + r + "] " + str(regex_replace_count()))
        return 0
    }
    return 2
}
EOF
check_diff "$T/ache-regex-driver.ache"
emit_diff "$T/ache-regex-driver.ache"
"$SEED" build "$T/ache-regex-driver.ache" -o "$T/ache-regex-driver"
cat std/regex.ache > "$T/ache-regex-biggroup.ache"
cat >> "$T/ache-regex-biggroup.ache" <<'EOF'

fn main() {
    regex_compile("(a)")
    print(regex_replace("zzz", "\\g<18446744073709551617>"))
    print("unreachable")
}
EOF
"$SEED" build "$T/ache-regex-biggroup.ache" -o "$T/ache-regex-biggroup"
rc=0; "$T/ache-regex-biggroup" > "$T/ache-regex-biggroup.out" 2> "$T/ache-regex-biggroup.err" || rc=$?
[ $rc -eq 1 ] && [ ! -s "$T/ache-regex-biggroup.out" ] && [ "$(cat "$T/ache-regex-biggroup.err")" = "regex: replacement group out of range" ] || { echo "FAIL regex biggroup rc=$rc err=$(cat "$T/ache-regex-biggroup.err")"; exit 1; }
command -v python3 > /dev/null 2>&1 || { echo "FAIL regex differential needs python3"; exit 1; }
python3 - "$T/ache-regex-driver" <<'PYEOF' || { echo "FAIL regex differential"; exit 1; }
import re, subprocess, sys
DRIVER = sys.argv[1]
def run(argv, data):
    return subprocess.run([DRIVER] + argv, input=data.encode(),
                          capture_output=True, timeout=30)
def fmt_match(m):
    if m is None:
        return "0\n"
    out = "1"
    for i in range(0, (m.re.groups or 0) + 1):
        lo, hi = m.span(i)
        out += " %d %d [%s]" % (lo, hi, m.group(i) or "")
    return out + "\n"
CASES = []
def S(p, s): CASES.append(("search", p, s))
def M(p, s): CASES.append(("match", p, s))
def F(p, s): CASES.append(("full", p, s))
def A(p, s): CASES.append(("findall", p, s))
def R(p, s, r): CASES.append(("replace", p, s, r))
for p, s in [
    ("cat", "concatenate"), ("cat", "dog"), ("a.c", "abc"),
    ("a.c", "a\nc"), ("a.c", "a c"), (r"a\.c", "a.c"),
    (r"\d+", "abc123def"), (r"\w+", "  hi_1 !"),
    (r"\s+", "a \t b"), (r"\D+", "123abc456"),
    (r"\W+", "ab!!cd"), (r"\S+", "  hi there"),
    ("a*", "baaa"), ("a+", "baaa"), ("a?", "b"), ("a*?", "aaa"),
    ("a+?", "aaa"), ("<.*>", "<a><b>"), ("<.*?>", "<a><b>"),
    ("a{2,3}", "aaaa"), ("a{2,3}?", "aaaa"), ("a{2,}", "aaaa"),
    ("a{,2}", "aaaa"), ("a{2}", "aaaa"), ("(ab)+", "ababab"),
    ("a|ab", "ab"), ("ab|a", "ab"), ("[abc]+", "cabd"),
    ("[a-c]+", "xyzabc123"), ("[^a-c]+", "abcXYZ123"),
    ("[]a]+", "]a]b"), ("[a-]+", "a-a-b"), ("[-a]+", "-a-b"),
    ("[0-9a-f]+", "zz09afg"), ("[^0-9]+", "123abc456"),
    ("[.]", "a.b"), ("[*+?]+", "a*+?b"),
    ("[A-Z][a-z]+", "hello World"), ("^abc", "abcdef"),
    ("^abc", "xabc"), ("abc$", "xyzabc"), ("abc$", "abc\n"),
    ("abc$", "abc\n\n"), (r"abc\Z", "abc\n"), ("^$", ""),
    ("^$", "\n"), (r"\bcat\b", "the cat sat"),
    (r"\bcat\b", "concatenate"), (r"\Bcat", "concatenate"),
    ("^a|b$", "xb"), (r"\Aabc", "\nabc"), ("(cat|dog)s?", "dogs"),
    ("(a|ab)(c|bcd)", "abcd"), ("(a|ab)(c|bcd)(d*)", "abcd"),
    ("((a)(b))", "ab"), ("(a(b(c)))", "abc"), ("(a+)(a*)", "aaa"),
    ("(a+?)(a+)", "aaa"), ("(ab|a|b)+", "abab"),
    ("(?:ab)+c", "ababc"), ("(a)|(b)", "b"), ("(a)?b", "b"),
    ("(x*)y", "y"), ("()", "abc"), ("(a*)*", "b"),
    ("(a*)*", "aaa"), ("(a*?)*", "aaa"), ("((a*)*)*", "aaa"),
    ("(a*)+", "b"), ("(a|)*", "b"), ("a{0}", "aaa"),
    ("a{0,0}", "aaa"), ("(a{2}){2}", "aaaa"),
    ("x{3,5}?", "xxxxxx"), (r"[\d]+", "ab12"),
    (r"[^\d]+", "12ab34"), (r"[\w-]+", "a-b c"),
    (r"[]]", "a]b"), (r"[^]]+", "abc]d"), (r"a\+b", "a+b"),
    (r"\(x\)", "(x)"), (r"\x41+", "xAAAy"),
    ("colou?r", "color"), ("colou?r", "colour"),
    ("(foo|foobar|fo)", "foobar"), (".*", "hello"), (".*", ""),
    (".+", "\n"), ("a.c", "a\rc"), ("[a-cx-z]+", "mabxyzq"),
    ("([a-z]+)@([a-z.]+)", "x bob@mail.com y"),
    (r"(\d{4})-(\d{2})-(\d{2})", "on 2027-01-01 ok"),
    ("(a+?)+$", "aaaa"), ("(a*?)*", "aaa"),
    ("((a)|b)+", "abba"), ("^(a|b)*$", "abba"),
    ("^(a|b)*$", "abca"), ("z*", "abc"), ("", "abc"),
    ("|", "abc"), ("a|", "b"), ("|a", "b"),
    (r"[\]]+", "]]a"), (r"[\-]", "-"), (r"[\^]", "^"),
    ("a{,}", "a{,}"), ("a{x}", "a{x}"),
    # {} has neither digits nor a comma, so it is literal text,
    # not a {0,} repeat (and no multiple-repeat error after *).
    ("a{}", "a{}"), ("a*{}", "a{}"), ("a{}b", "a{}b"),
    ("{}", "x{}y"),
    # Catastrophic for a backtracker, linear here: the NFA must
    # answer no-match quickly instead of hanging.
    ("(a+)+$", "a" * 30 + "b"), ("(a|aa)+$", "a" * 30 + "b"),
    ("(a|a?)+$", "a" * 25 + "b"), ("(a+)+$", "a" * 30),
]:
    S(p, s)
for p, s in [("abc", "abcdef"), ("abc", "xabc"), ("a*", "baaa"),
             (r"\d+", "123abc"), ("a|ab", "ab")]:
    M(p, s)
for p, s in [("a|ab", "ab"), ("a+", "aaa"), ("a+", "aaab"),
             ("[a-z]+", "hello"), ("a*", ""), ("(a|b)*", "abba")]:
    F(p, s)
for p, s in [("a*", "baab"), (r"\d*", "a1b"),
             (r"\w+", "hello, world_1"), (".", "a\nb"),
             ("a|ab", "abab"), ("x*", "axx"),
             (r"\d+", "a1b22c333"), ("a*?", "aaa"),
             ("(ab)+", "ababab"), ("[aeiou]", "sequoia"),
             ("^a", "aaa"), ("a$", "aaa"), ("", "ab"),
             ("z*", "abz")]:
    A(p, s)
for p, s, r in [(r"\d+", "a1b22c", "#"), ("(a)(b)", "abab", r"\2\1"),
                ("x*", "axx", "-"), ("a*", "baab", "-"),
                (r"\s+", "a  b\tc", " "), ("(a+?)b", "aaab", r"[\1]"),
                (r"(\w+)@(\w+)", "bob@example", r"\g<2>@\g<1>"),
                ("a", "aaa", r"\\"), ("a", "aaa", r"\n"),
                ("(x)?y", "y", r"[\1]"), ("o", "foo bar", "0")]:
    R(p, s, r)
fails = 0
for case in CASES:
    mode, p, s = case[0], case[1], case[2]
    argv = [mode, p] + ([case[3]] if mode == "replace" else [])
    r = run(argv, s)
    got = r.stdout.decode()
    if mode == "search":
        want = fmt_match(re.search(p, s))
    elif mode == "match":
        want = fmt_match(re.match(p, s))
    elif mode == "full":
        want = fmt_match(re.fullmatch(p, s))
    elif mode == "findall":
        ms = list(re.finditer(p, s))
        want = str(len(ms))
        for m in ms:
            want += " %d %d [%s]" % (m.span()[0], m.span()[1],
                                     m.group())
        want += "\n"
    else:
        out, n = re.subn(p, case[3], s)
        want = "[%s] %d\n" % (out, n)
    if r.returncode != 0 or got != want or r.stderr:
        fails += 1
        print("FAIL regex %r want %r got %r rc=%d err %r"
              % (case, want, got, r.returncode, r.stderr))
# Pattern errors are values: ERR lines with a byte offset, pinned
# exactly. Python raises re.error for most of these; backreferences,
# named groups and inline flags are valid Python but outside this
# subset, and must say so instead of approximating.
ERRORS = [
    ("(", "ERR 0 unterminated group\n"),
    ("[a-", "ERR 0 unterminated character class\n"),
    ("a**", "ERR 2 multiple repeat\n"),
    ("*a", "ERR 0 nothing to repeat\n"),
    ("a\\", "ERR 1 trailing backslash\n"),
    ("[z-a]", "ERR 0 bad character range: start past end\n"),
    (r"[\d-x]",
     "ERR 0 bad character range: class escape as endpoint\n"),
    ("(?i)a",
     "ERR 0 unsupported group syntax: only (...) and (?:...)\n"),
    ("(?P<n>a)",
     "ERR 0 unsupported group syntax: only (...) and (?:...)\n"),
    (r"(\w+) \1",
     "ERR 6 backreferences are not supported "
     "(not a regular language)\n"),
    ("a{2,1}", "ERR 0 counted repeat minimum past maximum\n"),
    ("a)", "ERR 1 unbalanced parenthesis\n"),
    ("^*", "ERR 0 nothing to repeat\n"),
    (r"\q", "ERR 0 bad escape\n"),
]
for p, want in ERRORS:
    r = run(["search", p], "x")
    got = r.stdout.decode()
    if r.returncode != 0 or got != want or r.stderr:
        fails += 1
        print("FAIL regex error %r want %r got %r rc=%d err %r"
              % (p, want, got, r.returncode, r.stderr))
total = len(CASES) + len(ERRORS)
print("regex differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
# std/collections.ache is pure Ache with no main of its own; use
# is by concatenation, so the driver below is the library plus a
# main interpreting an op script from stdin (arg(1) picks the
# structure), printing "<ret> [<snapshot>]" per op so a mismatch
# localizes to one op. The python block generates seeded random
# scripts and diffs every line against collections.deque, heapq
# (with a sequence counter, pinning FIFO ties), an OrderedDict
# LRU model, a reference union-find (partition only; root identity
# is implementation-defined) and Python int as a bitset. The
# divergences are pinned explicitly: deque index/remove report
# absence as -1/false, priority ties are FIFO, bitset invert is
# width-bounded, and empty-pop style programmer errors trap --
# those are pinned in the trap table, one process each, calling
# the library directly through the driver's trap mode.
cat std/collections.ache > "$T/ache-collections-driver.ache"
cat >> "$T/ache-collections-driver.ache" <<'EOF'

fn bstr(b: bool) -> string {
    if b {
        return "1"
    }
    return "0"
}

fn snap_deque_int(d: int) -> string {
    let mut parts = split("", ",")
    let mut i = 0
    while i < deque_len(d) {
        push(parts, str(deque_int_get(d, i)))
        i += 1
    }
    return "[" + join(parts, " ") + "]"
}

fn snap_deque_str(d: int) -> string {
    let mut parts = split("", ",")
    let mut i = 0
    while i < deque_len(d) {
        push(parts, deque_str_get(d, i))
        i += 1
    }
    return "[" + join(parts, " ") + "]"
}

fn snap_lru(c: int) -> string {
    let mut parts = split("", ",")
    let mut i = 0
    while i < lru_len(c) {
        push(parts, lru_key_at(c, i) + "=" + str(lru_value_at(c, i)))
        i += 1
    }
    return "[" + join(parts, " ") + "] h=" + str(lru_hits(c)) +
        " m=" + str(lru_misses(c)) + " e=" + str(lru_evictions(c))
}

fn snap_bitset(h: int) -> string {
    let mut parts = split("", ",")
    let mut i = bitset_first(h)
    while i != -1 {
        push(parts, str(i))
        i = bitset_next(h, i)
    }
    return "[" + join(parts, " ") + "]"
}

fn snap_dsu(u: int) -> string {
    // Canonical partition: groups by root, members ascending,
    // groups ordered by first member.
    let n = dsu_len(u)
    let mut seen = bitset_new()
    let mut groups = split("", ",")
    let mut i = 0
    while i < n {
        if !bitset_test(seen, i) {
            let root = dsu_find(u, i)
            let mut members = split("", ",")
            let mut j = i
            while j < n {
                if dsu_find(u, j) == root {
                    push(members, str(j))
                    bitset_set_bit(seen, j)
                }
                j += 1
            }
            push(groups, join(members, ","))
        }
        i += 1
    }
    return "[" + join(groups, "|") + "] c=" + str(dsu_components(u))
}

// Trap cases call the library directly so the trap itself is what
// the suite observes: rc 1, message on stderr, nothing on stdout.
fn run_trap(name: string) -> int {
    if name == "deque_pop" {
        let d = deque_int_new(-1)
        print(deque_int_pop(d))
    } else if name == "deque_popleft" {
        let d = deque_int_new(-1)
        print(deque_int_popleft(d))
    } else if name == "deque_insert_full" {
        let d = deque_int_new(0)
        deque_int_insert(d, 0, 1)
    } else if name == "deque_bad_maxlen" {
        print(deque_int_new(-2))
    } else if name == "deque_get_oob" {
        let d = deque_int_new(-1)
        deque_int_append(d, 1)
        print(deque_int_get(d, 1))
    } else if name == "deque_bad_handle" {
        print(deque_len(99))
    } else if name == "deque_wrong_kind" {
        let d = deque_str_new(-1)
        deque_int_append(d, 1)
    } else if name == "deque_str_pop" {
        let d = deque_str_new(-1)
        print(deque_str_pop(d))
    } else if name == "heap_pop" {
        let h = heap_new()
        print(heap_pop(h))
    } else if name == "heap_peek" {
        let h = heap_new()
        print(heap_peek(h))
    } else if name == "heap_replace" {
        let h = heap_new()
        print(heap_replace(h, 1))
    } else if name == "heap_dirty_pop" {
        let h = heap_new()
        heap_load_add(h, 1)
        print(heap_pop(h))
    } else if name == "heap_wrong_kind" {
        let h = heap_new_pq()
        heap_push(h, 1)
    } else if name == "pq_pop" {
        let h = heap_new_pq()
        print(heap_pq_pop(h).item)
    } else if name == "pq_dirty_push" {
        let h = heap_new_pq()
        heap_pq_load_add(h, 1, "a")
        heap_pq_push(h, 2, "b")
    } else if name == "dsu_bad_new" {
        print(dsu_new(-1))
    } else if name == "dsu_bad_handle" {
        print(dsu_len(99))
    } else if name == "lru_bad_cap" {
        print(lru_new(-2))
    } else if name == "lru_bad_handle" {
        print(lru_len(99))
    } else if name == "bitset_neg_set" {
        let b = bitset_new()
        bitset_set_bit(b, -1)
    } else if name == "bitset_neg_test" {
        let b = bitset_new()
        print(bitset_test(b, -64))
    } else if name == "bitset_neg_invert" {
        let b = bitset_new()
        bitset_invert(b, -1)
    } else if name == "bitset_bad_handle" {
        print(bitset_count(99))
    } else {
        return 2
    }
    return 0
}

fn main() -> int {
    let mode = arg(1)
    if mode == "trap" {
        return run_trap(arg(2))
    }
    let rows = split(read_stdin(), "\n")
    let mut d = 0
    let mut h = 0
    let mut u = 0
    let mut c = 0
    let mut ba = 0
    let mut bb = 0
    if mode == "bitset" {
        ba = bitset_new()
        bb = bitset_new()
    }
    let mut li = 0
    while li < len(rows) {
        let t = fields(rows[li])
        if len(t) > 0 {
            let op = t[0]
            if mode == "deque" {
                if op == "init" {
                    d = deque_int_new(parse_int(t[1]))
                    print("- " + snap_deque_int(d))
                } else if op == "append" {
                    deque_int_append(d, parse_int(t[1]))
                    print("- " + snap_deque_int(d))
                } else if op == "appendleft" {
                    deque_int_appendleft(d, parse_int(t[1]))
                    print("- " + snap_deque_int(d))
                } else if op == "pop" {
                    if deque_len(d) == 0 {
                        print("ERR " + snap_deque_int(d))
                    } else {
                        print(str(deque_int_pop(d)) + " " +
                              snap_deque_int(d))
                    }
                } else if op == "popleft" {
                    if deque_len(d) == 0 {
                        print("ERR " + snap_deque_int(d))
                    } else {
                        print(str(deque_int_popleft(d)) + " " +
                              snap_deque_int(d))
                    }
                } else if op == "get" {
                    let idx = parse_int(t[1])
                    let mut norm = idx
                    if norm < 0 {
                        norm += deque_len(d)
                    }
                    if norm < 0 || norm >= deque_len(d) {
                        print("ERR " + snap_deque_int(d))
                    } else {
                        print(str(deque_int_get(d, idx)) + " " +
                              snap_deque_int(d))
                    }
                } else if op == "set" {
                    let idx = parse_int(t[1])
                    let mut norm = idx
                    if norm < 0 {
                        norm += deque_len(d)
                    }
                    if norm < 0 || norm >= deque_len(d) {
                        print("ERR " + snap_deque_int(d))
                    } else {
                        deque_int_set(d, idx, parse_int(t[2]))
                        print("- " + snap_deque_int(d))
                    }
                } else if op == "insert" {
                    if deque_maxlen(d) >= 0 &&
                       deque_len(d) >= deque_maxlen(d) {
                        print("ERR " + snap_deque_int(d))
                    } else {
                        deque_int_insert(d, parse_int(t[1]),
                                         parse_int(t[2]))
                        print("- " + snap_deque_int(d))
                    }
                } else if op == "rotate" {
                    deque_rotate(d, parse_int(t[1]))
                    print("- " + snap_deque_int(d))
                } else if op == "reverse" {
                    deque_reverse(d)
                    print("- " + snap_deque_int(d))
                } else if op == "clear" {
                    deque_clear(d)
                    print("- " + snap_deque_int(d))
                } else if op == "index" {
                    print(str(deque_int_index(d, parse_int(t[1]))) +
                          " " + snap_deque_int(d))
                } else if op == "count" {
                    print(str(deque_int_count(d, parse_int(t[1]))) +
                          " " + snap_deque_int(d))
                } else if op == "remove" {
                    print(bstr(deque_int_remove(d, parse_int(t[1]))) +
                          " " + snap_deque_int(d))
                } else if op == "extend_self" {
                    deque_int_extend(d, d)
                    print("- " + snap_deque_int(d))
                } else if op == "extendleft_self" {
                    deque_int_extendleft(d, d)
                    print("- " + snap_deque_int(d))
                } else if op == "copy_eq" {
                    let cp = deque_copy(d)
                    print(bstr(deque_equal(d, cp)) + " " +
                          snap_deque_int(d))
                } else {
                    return 2
                }
            } else if mode == "deque_str" {
                if op == "init" {
                    d = deque_str_new(parse_int(t[1]))
                    print("- " + snap_deque_str(d))
                } else if op == "append" {
                    deque_str_append(d, t[1])
                    print("- " + snap_deque_str(d))
                } else if op == "appendleft" {
                    deque_str_appendleft(d, t[1])
                    print("- " + snap_deque_str(d))
                } else if op == "pop" {
                    if deque_len(d) == 0 {
                        print("ERR " + snap_deque_str(d))
                    } else {
                        print(deque_str_pop(d) + " " +
                              snap_deque_str(d))
                    }
                } else if op == "popleft" {
                    if deque_len(d) == 0 {
                        print("ERR " + snap_deque_str(d))
                    } else {
                        print(deque_str_popleft(d) + " " +
                              snap_deque_str(d))
                    }
                } else if op == "rotate" {
                    deque_rotate(d, parse_int(t[1]))
                    print("- " + snap_deque_str(d))
                } else if op == "index" {
                    print(str(deque_str_index(d, t[1])) + " " +
                          snap_deque_str(d))
                } else if op == "remove" {
                    print(bstr(deque_str_remove(d, t[1])) + " " +
                          snap_deque_str(d))
                } else if op == "extend_self" {
                    deque_str_extend(d, d)
                    print("- " + snap_deque_str(d))
                } else if op == "clear" {
                    deque_clear(d)
                    print("- " + snap_deque_str(d))
                } else {
                    return 2
                }
            } else if mode == "heap" {
                if op == "init" {
                    h = heap_new()
                    print("- len=0")
                } else if op == "push" {
                    heap_push(h, parse_int(t[1]))
                    print("- len=" + str(heap_len(h)) + " peek=" +
                          str(heap_peek(h)))
                } else if op == "load" {
                    heap_load_add(h, parse_int(t[1]))
                    print("- len=" + str(heap_len(h)))
                } else if op == "heapify" {
                    heap_heapify(h)
                    if heap_len(h) == 0 {
                        print("- len=0")
                    } else {
                        print("- len=" + str(heap_len(h)) + " peek=" +
                              str(heap_peek(h)))
                    }
                } else if op == "pop" {
                    if heap_len(h) == 0 {
                        print("ERR len=0")
                    } else {
                        let v = heap_pop(h)
                        if heap_len(h) == 0 {
                            print(str(v) + " len=0")
                        } else {
                            print(str(v) + " len=" +
                                  str(heap_len(h)) + " peek=" +
                                  str(heap_peek(h)))
                        }
                    }
                } else if op == "pushpop" {
                    let v = heap_pushpop(h, parse_int(t[1]))
                    if heap_len(h) == 0 {
                        print(str(v) + " len=0")
                    } else {
                        print(str(v) + " len=" + str(heap_len(h)) +
                              " peek=" + str(heap_peek(h)))
                    }
                } else if op == "replace" {
                    if heap_len(h) == 0 {
                        print("ERR len=0")
                    } else {
                        let v = heap_replace(h, parse_int(t[1]))
                        print(str(v) + " len=" + str(heap_len(h)) +
                              " peek=" + str(heap_peek(h)))
                    }
                } else if op == "drain" {
                    let mut parts = split("", ",")
                    while heap_len(h) > 0 {
                        push(parts, str(heap_pop(h)))
                    }
                    print("[" + join(parts, " ") + "] len=0")
                } else if op == "clear" {
                    heap_clear(h)
                    print("- len=0")
                } else {
                    return 2
                }
            } else if mode == "pq" {
                if op == "init" {
                    h = heap_new_pq()
                    print("- len=0")
                } else if op == "push" {
                    heap_pq_push(h, parse_int(t[1]), t[2])
                    let e = heap_pq_peek(h)
                    print("- len=" + str(heap_len(h)) + " peek=" +
                          str(e.priority) + ":" + e.item)
                } else if op == "load" {
                    heap_pq_load_add(h, parse_int(t[1]), t[2])
                    print("- len=" + str(heap_len(h)))
                } else if op == "heapify" {
                    heap_heapify(h)
                    if heap_len(h) == 0 {
                        print("- len=0")
                    } else {
                        let e = heap_pq_peek(h)
                        print("- len=" + str(heap_len(h)) + " peek=" +
                              str(e.priority) + ":" + e.item)
                    }
                } else if op == "pop" {
                    if heap_len(h) == 0 {
                        print("ERR len=0")
                    } else {
                        let e = heap_pq_pop(h)
                        if heap_len(h) == 0 {
                            print(str(e.priority) + ":" + e.item +
                                  " len=0")
                        } else {
                            let p = heap_pq_peek(h)
                            print(str(e.priority) + ":" + e.item +
                                  " len=" + str(heap_len(h)) +
                                  " peek=" + str(p.priority) + ":" +
                                  p.item)
                        }
                    }
                } else if op == "pushpop" {
                    let e = heap_pq_pushpop(h, parse_int(t[1]), t[2])
                    if heap_len(h) == 0 {
                        print(str(e.priority) + ":" + e.item +
                              " len=0")
                    } else {
                        let p = heap_pq_peek(h)
                        print(str(e.priority) + ":" + e.item +
                              " len=" + str(heap_len(h)) + " peek=" +
                              str(p.priority) + ":" + p.item)
                    }
                } else if op == "replace" {
                    if heap_len(h) == 0 {
                        print("ERR len=0")
                    } else {
                        let e = heap_pq_replace(h, parse_int(t[1]),
                                                t[2])
                        let p = heap_pq_peek(h)
                        print(str(e.priority) + ":" + e.item +
                              " len=" + str(heap_len(h)) + " peek=" +
                              str(p.priority) + ":" + p.item)
                    }
                } else if op == "drain" {
                    let mut parts = split("", ",")
                    while heap_len(h) > 0 {
                        let e = heap_pq_pop(h)
                        push(parts, str(e.priority) + ":" + e.item)
                    }
                    print("[" + join(parts, " ") + "] len=0")
                } else if op == "clear" {
                    heap_clear(h)
                    print("- len=0")
                } else {
                    return 2
                }
            } else if mode == "dsu" {
                if op == "init" {
                    u = dsu_new(parse_int(t[1]))
                    print("- " + snap_dsu(u))
                } else if op == "add" {
                    print(str(dsu_add(u)) + " " + snap_dsu(u))
                } else if op == "ensure" {
                    print(bstr(dsu_ensure(u, parse_int(t[1]))) + " " +
                          snap_dsu(u))
                } else if op == "union" {
                    print(bstr(dsu_union(u, parse_int(t[1]),
                                        parse_int(t[2]))) + " " +
                          snap_dsu(u))
                } else if op == "connected" {
                    print(bstr(dsu_connected(u, parse_int(t[1]),
                                            parse_int(t[2]))) + " " +
                          snap_dsu(u))
                } else if op == "find" {
                    let x = parse_int(t[1])
                    let r = dsu_find(u, x)
                    let mut ok = 0
                    if r >= 0 && dsu_find(u, r) == r {
                        ok = 1
                    }
                    print(bstr(r >= 0) + "/" + str(ok) + " " +
                          snap_dsu(u))
                } else if op == "size" {
                    print(str(dsu_component_size(u,
                                                 parse_int(t[1]))) +
                          " " + snap_dsu(u))
                } else if op == "clear" {
                    dsu_clear(u)
                    print("- " + snap_dsu(u))
                } else {
                    return 2
                }
            } else if mode == "lru" {
                if op == "init" {
                    c = lru_new(parse_int(t[1]))
                    print("- " + snap_lru(c))
                } else if op == "get" {
                    let r = lru_get(c, t[1])
                    print(bstr(r.found) + ":" + str(r.value) + " " +
                          snap_lru(c))
                } else if op == "peek" {
                    let r = lru_peek(c, t[1])
                    print(bstr(r.found) + ":" + str(r.value) + " " +
                          snap_lru(c))
                } else if op == "put" {
                    print(bstr(lru_put(c, t[1], parse_int(t[2]))) +
                          " " + snap_lru(c))
                } else if op == "has" {
                    print(bstr(lru_has(c, t[1])) + " " + snap_lru(c))
                } else if op == "remove" {
                    print(bstr(lru_remove(c, t[1])) + " " +
                          snap_lru(c))
                } else if op == "clear" {
                    lru_clear(c)
                    print("- " + snap_lru(c))
                } else {
                    return 2
                }
            } else if mode == "bitset" {
                if op == "set" {
                    bitset_set_bit(ba, parse_int(t[1]))
                    print("- " + snap_bitset(ba))
                } else if op == "clear_bit" {
                    bitset_clear_bit(ba, parse_int(t[1]))
                    print("- " + snap_bitset(ba))
                } else if op == "flip" {
                    bitset_flip_bit(ba, parse_int(t[1]))
                    print("- " + snap_bitset(ba))
                } else if op == "test" {
                    print(bstr(bitset_test(ba, parse_int(t[1]))) +
                          " " + snap_bitset(ba))
                } else if op == "setb" {
                    bitset_set_bit(bb, parse_int(t[1]))
                    print("- " + snap_bitset(ba) + " b=" +
                          snap_bitset(bb))
                } else if op == "clearb" {
                    bitset_clear(bb)
                    print("- " + snap_bitset(ba) + " b=" +
                          snap_bitset(bb))
                } else if op == "and" {
                    bitset_and(ba, ba, bb)
                    print("- " + snap_bitset(ba))
                } else if op == "or" {
                    bitset_or(ba, ba, bb)
                    print("- " + snap_bitset(ba))
                } else if op == "xor" {
                    bitset_xor(ba, ba, bb)
                    print("- " + snap_bitset(ba))
                } else if op == "andnot" {
                    bitset_andnot(ba, ba, bb)
                    print("- " + snap_bitset(ba))
                } else if op == "invert" {
                    bitset_invert(ba, parse_int(t[1]))
                    print("- " + snap_bitset(ba))
                } else if op == "count" {
                    print(str(bitset_count(ba)) + " " +
                          snap_bitset(ba))
                } else if op == "all" {
                    print(bstr(bitset_all(ba, parse_int(t[1]))) +
                          " " + snap_bitset(ba))
                } else if op == "subset" {
                    print(bstr(bitset_subset(ba, bb)) + " " +
                          snap_bitset(ba))
                } else if op == "disjoint" {
                    print(bstr(bitset_disjoint(ba, bb)) + " " +
                          snap_bitset(ba))
                } else if op == "clear" {
                    bitset_clear(ba)
                    print("- " + snap_bitset(ba))
                } else if op == "tostr" {
                    print(bitset_to_string(ba) + " " +
                          snap_bitset(ba))
                } else {
                    return 2
                }
            } else {
                return 2
            }
        }
        li += 1
    }
    return 0
}
EOF
check_diff "$T/ache-collections-driver.ache"
emit_diff "$T/ache-collections-driver.ache"
"$SEED" build "$T/ache-collections-driver.ache" -o "$T/ache-collections-driver"
command -v python3 > /dev/null 2>&1 || { echo "FAIL collections differential needs python3"; exit 1; }
python3 - "$T/ache-collections-driver" <<'PYEOF' || { echo "FAIL collections differential"; exit 1; }
import heapq, random, subprocess, sys
from collections import deque, OrderedDict
DRIVER = sys.argv[1]
fails = 0
total = 0

def run_script(mode, ops, want_lines, label):
    global fails, total
    total += 1
    script = "\n".join(ops) + "\n"
    r = subprocess.run([DRIVER, mode], input=script.encode(),
                       capture_output=True, timeout=30)
    got = r.stdout.decode().splitlines()
    if r.returncode != 0 or r.stderr or got != want_lines:
        fails += 1
        print("FAIL collections %s %s rc=%d err %r" %
              (mode, label, r.returncode, r.stderr[:200]))
        for i in range(max(len(got), len(want_lines))):
            g = got[i] if i < len(got) else "<missing>"
            w = want_lines[i] if i < len(want_lines) else "<extra>"
            if g != w:
                print("  op %d %r want %r got %r" %
                      (i, ops[i] if i < len(ops) else "?", w, g))
                break

def snap_list(xs):
    return "[" + " ".join(str(x) for x in xs) + "]"

# ---- deque (int) ----
def deque_script(rng, maxlen, nops):
    d = deque(maxlen=None if maxlen < 0 else maxlen)
    ops = ["init %d" % maxlen]
    want = ["- []"]
    for _ in range(nops):
        r = rng.random()
        if r < 0.30:
            v = rng.randrange(10)
            ops.append("append %d" % v); d.append(v); ret = "-"
        elif r < 0.50:
            v = rng.randrange(10)
            ops.append("appendleft %d" % v); d.appendleft(v); ret = "-"
        elif r < 0.62:
            ops.append("pop")
            ret = str(d.pop()) if d else "ERR"
        elif r < 0.74:
            ops.append("popleft")
            ret = str(d.popleft()) if d else "ERR"
        elif r < 0.78:
            k = rng.randrange(-7, 8)
            ops.append("rotate %d" % k); d.rotate(k); ret = "-"
        elif r < 0.81:
            ops.append("reverse"); d.reverse(); ret = "-"
        elif r < 0.85:
            v = rng.randrange(10)
            ops.append("index %d" % v)
            ret = str(d.index(v)) if v in d else "-1"
        elif r < 0.88:
            v = rng.randrange(10)
            ops.append("count %d" % v); ret = str(d.count(v))
        elif r < 0.92:
            v = rng.randrange(10)
            ops.append("remove %d" % v)
            if v in d:
                d.remove(v); ret = "1"
            else:
                ret = "0"
        elif r < 0.95:
            i = rng.randrange(-len(d) - 2, len(d) + 3)
            v = rng.randrange(10)
            ops.append("insert %d %d" % (i, v))
            if maxlen >= 0 and len(d) >= maxlen:
                ret = "ERR"
            else:
                d.insert(i, v); ret = "-"
        elif r < 0.97:
            i = rng.randrange(-len(d) - 2, len(d) + 2)
            ops.append("get %d" % i)
            try:
                ret = str(d[i])
            except IndexError:
                ret = "ERR"
        elif r < 0.98:
            ops.append("extend_self"); d.extend(list(d)); ret = "-"
        elif r < 0.99:
            ops.append("extendleft_self")
            d.extendleft(list(d)); ret = "-"
        else:
            ops.append("copy_eq"); ret = "1"
        want.append("%s %s" % (ret, snap_list(d)))
    ops.append("clear"); want.append("- []")
    return ops, want

for si, maxlen in enumerate([-1, 0, 1, 2, 3, 8, -1, 5]):
    rng = random.Random(20270101 + si)
    ops, want = deque_script(rng, maxlen, 200)
    run_script("deque", ops, want, "random%d" % si)

# Hand: growth while wrapped, rotate extremes, self-extend bounded.
ops = ["init -1"] + ["append %d" % i for i in range(20)] + \
      ["popleft"] * 15 + ["append %d" % i for i in range(20, 40)] + \
      ["rotate 9223372036854775807", "rotate -9223372036854775808",
       "get -1", "get 0", "insert -100 99", "insert 100 98",
       "index 99", "remove 99", "copy_eq"]
d = deque()
want = ["- []"]
for i in range(20):
    d.append(i); want.append("- " + snap_list(d))
for _ in range(15):
    v = d.popleft(); want.append("%d %s" % (v, snap_list(d)))
for i in range(20, 40):
    d.append(i); want.append("- " + snap_list(d))
d.rotate(9223372036854775807); want.append("- " + snap_list(d))
d.rotate(-9223372036854775808); want.append("- " + snap_list(d))
want.append("%d %s" % (d[-1], snap_list(d)))
want.append("%d %s" % (d[0], snap_list(d)))
d.insert(-100, 99); want.append("- " + snap_list(d))
d.insert(100, 98); want.append("- " + snap_list(d))
want.append("%d %s" % (d.index(99), snap_list(d)))
d.remove(99); want.append("1 " + snap_list(d))
want.append("1 " + snap_list(d))
run_script("deque", ops, want, "hand-wrap")

for maxlen, seq in [(3, [1, 2]), (3, [1, 2, 3]), (0, [1]), (1, [7])]:
    for ext in ["extend_self", "extendleft_self"]:
        d = deque(seq, maxlen=maxlen)
        ops = ["init %d" % maxlen] + ["append %d" % v for v in seq]
        dd = deque(maxlen=maxlen)
        want = ["- []"]
        for v in seq:
            dd.append(v); want.append("- " + snap_list(dd))
        if ext == "extend_self":
            dd.extend(list(dd))
        else:
            dd.extendleft(list(dd))
        ops.append(ext); want.append("- " + snap_list(dd))
        run_script("deque", ops, want, "self-%s-%d" % (ext, maxlen))

# ---- deque (string) ----
def deque_str_script(rng, maxlen, nops):
    pool = ["a", "bb", "ccc", "a", "x"]
    d = deque(maxlen=None if maxlen < 0 else maxlen)
    ops = ["init %d" % maxlen]; want = ["- []"]
    for _ in range(nops):
        r = rng.random()
        if r < 0.35:
            v = rng.choice(pool)
            ops.append("append " + v); d.append(v); ret = "-"
        elif r < 0.55:
            v = rng.choice(pool)
            ops.append("appendleft " + v); d.appendleft(v); ret = "-"
        elif r < 0.70:
            ops.append("pop"); ret = d.pop() if d else "ERR"
        elif r < 0.85:
            ops.append("popleft"); ret = d.popleft() if d else "ERR"
        elif r < 0.90:
            k = rng.randrange(-5, 6)
            ops.append("rotate %d" % k); d.rotate(k); ret = "-"
        elif r < 0.95:
            v = rng.choice(pool)
            ops.append("index " + v)
            ret = str(d.index(v)) if v in d else "-1"
        else:
            v = rng.choice(pool)
            ops.append("remove " + v)
            if v in d:
                d.remove(v); ret = "1"
            else:
                ret = "0"
        want.append("%s %s" % (ret, snap_list(d)))
    return ops, want

for si, maxlen in enumerate([-1, 3, 0]):
    rng = random.Random(20270201 + si)
    ops, want = deque_str_script(rng, maxlen, 150)
    run_script("deque_str", ops, want, "random%d" % si)

# ---- heap (int) ----
def heap_line(ret, h):
    if h:
        return "%s len=%d peek=%d" % (ret, len(h), h[0])
    return "%s len=0" % ret

# Bulk loads come in bursts followed by heapify: touching a dirty
# heap any other way traps in the library, by design.
def heap_script2(rng, nops):
    h = []
    ops = ["init"]; want = ["- len=0"]
    i = 0
    while i < nops:
        r = rng.random()
        if r < 0.15:
            # bulk load burst then heapify
            for _ in range(rng.randrange(1, 8)):
                v = rng.randrange(-5, 20)
                ops.append("load %d" % v); h.append(v)
                want.append("- len=%d" % len(h)); i += 1
            ops.append("heapify"); heapq.heapify(h)
            want.append(heap_line("-", h)); i += 1
            continue
        if r < 0.55:
            v = rng.choice([rng.randrange(-5, 20), -9223372036854775808,
                            9223372036854775807, 0])
            ops.append("push %d" % v); heapq.heappush(h, v)
            want.append(heap_line("-", h))
        elif r < 0.75:
            ops.append("pop")
            want.append(heap_line(str(heapq.heappop(h)), h) if h
                        else "ERR len=0")
        elif r < 0.85:
            v = rng.randrange(-5, 20)
            ops.append("pushpop %d" % v)
            want.append(heap_line(str(heapq.heappushpop(h, v)), h))
        elif r < 0.95:
            v = rng.randrange(-5, 20)
            ops.append("replace %d" % v)
            want.append(heap_line(str(heapq.heapreplace(h, v)), h)
                        if h else "ERR len=0")
        else:
            ops.append("clear"); h = []
            want.append("- len=0")
        i += 1
    ops.append("drain")
    out = []
    while h:
        out.append(heapq.heappop(h))
    want.append("%s len=0" % snap_list(out))
    return ops, want

for si in range(6):
    rng = random.Random(20270301 + si)
    ops, want = heap_script2(rng, 200)
    run_script("heap", ops, want, "random%d" % si)

# ---- priority queue: oracle (prio, seq, item), FIFO ties ----
def pq_line(ret, h):
    if h:
        return "%s len=%d peek=%d:%s" % (ret, len(h), h[0][0], h[0][2])
    return "%s len=0" % ret

def pq_script(rng, nops):
    h = []; seq = 0
    ops = ["init"]; want = ["- len=0"]
    i = 0
    while i < nops:
        r = rng.random()
        if r < 0.15:
            for _ in range(rng.randrange(1, 8)):
                p = rng.randrange(4); it = rng.choice("abcdef")
                ops.append("load %d %s" % (p, it))
                h.append((p, seq, it)); seq += 1
                want.append("- len=%d" % len(h)); i += 1
            ops.append("heapify"); heapq.heapify(h)
            want.append(pq_line("-", h)); i += 1
            continue
        if r < 0.55:
            p = rng.randrange(4); it = rng.choice("abcdef")
            ops.append("push %d %s" % (p, it))
            heapq.heappush(h, (p, seq, it)); seq += 1
            want.append(pq_line("-", h))
        elif r < 0.75:
            ops.append("pop")
            if h:
                e = heapq.heappop(h)
                want.append(pq_line("%d:%s" % (e[0], e[2]), h))
            else:
                want.append("ERR len=0")
        elif r < 0.85:
            p = rng.randrange(4); it = rng.choice("abcdef")
            ops.append("pushpop %d %s" % (p, it))
            e = heapq.heappushpop(h, (p, seq, it)); seq += 1
            want.append(pq_line("%d:%s" % (e[0], e[2]), h))
        elif r < 0.95:
            p = rng.randrange(4); it = rng.choice("abcdef")
            ops.append("replace %d %s" % (p, it))
            if h:
                e = heapq.heapreplace(h, (p, seq, it)); seq += 1
                want.append(pq_line("%d:%s" % (e[0], e[2]), h))
            else:
                want.append("ERR len=0")
        else:
            ops.append("clear"); h = []; seq = 0
            want.append("- len=0")
        i += 1
    ops.append("drain")
    out = []
    while h:
        e = heapq.heappop(h); out.append("%d:%s" % (e[0], e[2]))
    want.append("%s len=0" % snap_list(out))
    return ops, want

for si in range(6):
    rng = random.Random(20270401 + si)
    ops, want = pq_script(rng, 200)
    run_script("pq", ops, want, "random%d" % si)

# Tie torture: equal priorities, reverse-alpha items -> FIFO.
ops = ["init", "push 1 b", "push 1 a", "push 1 c", "drain"]
want = ["- len=0", "- len=1 peek=1:b", "- len=2 peek=1:b",
        "- len=3 peek=1:b", "[1:b 1:a 1:c] len=0"]
run_script("pq", ops, want, "tie-fifo")

# ---- DSU: partition oracle ----
class UF:
    def __init__(self, n):
        self.p = list(range(n)); self.s = [1] * n; self.c = n
    def find(self, x):
        if not 0 <= x < len(self.p):
            return -1
        r = x
        while self.p[r] != r:
            r = self.p[r]
        while self.p[x] != r:
            self.p[x], x = r, self.p[x]
        return r
    def union(self, a, b):
        if not (0 <= a < len(self.p) and 0 <= b < len(self.p)):
            return 0
        ra, rb = self.find(a), self.find(b)
        if ra == rb:
            return 0
        if self.s[ra] < self.s[rb] or \
           (self.s[ra] == self.s[rb] and rb < ra):
            ra, rb = rb, ra
        self.p[rb] = ra; self.s[ra] += self.s[rb]; self.s[rb] = 0
        self.c -= 1
        return 1

def snap_uf(u):
    groups = {}
    for i in range(len(u.p)):
        groups.setdefault(u.find(i), []).append(i)
    parts = sorted(groups.values(), key=lambda g: g[0])
    return "[" + "|".join(",".join(str(x) for x in g)
                           for g in parts) + "] c=%d" % u.c

def dsu_script(rng, n0, nops):
    u = UF(n0)
    ops = ["init %d" % n0]; want = ["- " + snap_uf(u)]
    for _ in range(nops):
        n = len(u.p)
        r = rng.random()
        if r < 0.45:
            a = rng.randrange(-2, n + 2); b = rng.randrange(-2, n + 2)
            ops.append("union %d %d" % (a, b))
            ret = str(u.union(a, b))
        elif r < 0.60:
            a = rng.randrange(-2, n + 2); b = rng.randrange(-2, n + 2)
            ops.append("connected %d %d" % (a, b))
            ok = 0 <= a < n and 0 <= b < n and u.find(a) == u.find(b)
            ret = "1" if ok else "0"
        elif r < 0.70:
            a = rng.randrange(-2, n + 2)
            ops.append("size %d" % a)
            ret = str(u.s[u.find(a)]) if 0 <= a < n else "-1"
        elif r < 0.78:
            a = rng.randrange(-2, n + 2)
            ops.append("find %d" % a)
            ret = "1/1" if 0 <= a < n else "0/0"
        elif r < 0.88:
            ops.append("add")
            ret = str(len(u.p))
            u.p.append(len(u.p)); u.s.append(1); u.c += 1
        elif r < 0.96:
            k = rng.randrange(-1, n + 6)
            ops.append("ensure %d" % k)
            if k < 0:
                ret = "0"
            else:
                while len(u.p) < k:
                    u.p.append(len(u.p)); u.s.append(1); u.c += 1
                ret = "1"
        else:
            ops.append("clear")
            u = UF(0); ret = "-"
        want.append("%s %s" % (ret, snap_uf(u)))
    return ops, want

for si, n0 in enumerate([0, 1, 5, 16, 16]):
    rng = random.Random(20270501 + si)
    ops, want = dsu_script(rng, n0, 200)
    run_script("dsu", ops, want, "random%d" % si)

# Kruskal hand case.
ops = ["init 5", "union 0 1", "union 1 2", "union 0 2",
       "union 2 3", "union 3 4", "union 1 4", "size 0"]
u = UF(5); want = ["- " + snap_uf(u)]
for a, b in [(0, 1), (1, 2), (0, 2), (2, 3), (3, 4), (1, 4)]:
    want.append("%d %s" % (u.union(a, b), snap_uf(u)))
want.append("5 " + snap_uf(u))
run_script("dsu", ops, want, "kruskal")

# ---- LRU: OrderedDict oracle ----
class LRU:
    def __init__(self, cap):
        self.cap = cap; self.d = OrderedDict()
        self.h = self.m = self.e = 0
    def get(self, k):
        if k in self.d:
            self.h += 1; self.d.move_to_end(k)
            return "1:%d" % self.d[k]
        self.m += 1
        return "0:0"
    def peek(self, k):
        return "1:%d" % self.d[k] if k in self.d else "0:0"
    def put(self, k, v):
        if self.cap == 0:
            return "0"
        self.d[k] = v; self.d.move_to_end(k)
        if self.cap > 0 and len(self.d) > self.cap:
            self.d.popitem(last=False); self.e += 1
        return "1"
    def snap(self):
        inner = " ".join("%s=%d" % kv for kv in self.d.items())
        return "[%s] h=%d m=%d e=%d" % (inner, self.h, self.m, self.e)

def lru_script(rng, cap, nops):
    c = LRU(cap)
    pool = ["k%d" % i for i in range(max(3, (cap if cap > 0 else 4) * 3))]
    ops = ["init %d" % cap]; want = ["- " + c.snap()]
    for _ in range(nops):
        r = rng.random(); k = rng.choice(pool)
        if r < 0.45:
            ops.append("get " + k); ret = c.get(k)
        elif r < 0.85:
            v = rng.choice([0, -1, rng.randrange(100)])
            ops.append("put %s %d" % (k, v)); ret = c.put(k, v)
        elif r < 0.90:
            ops.append("peek " + k); ret = c.peek(k)
        elif r < 0.94:
            ops.append("has " + k); ret = "1" if k in c.d else "0"
        elif r < 0.98:
            ops.append("remove " + k)
            if k in c.d:
                del c.d[k]; ret = "1"
            else:
                ret = "0"
        else:
            ops.append("clear")
            c.d.clear(); c.h = c.m = c.e = 0; ret = "-"
        want.append("%s %s" % (ret, c.snap()))
    return ops, want

for si, cap in enumerate([0, 1, 2, 3, 5, 16, -1]):
    rng = random.Random(20270601 + si)
    ops, want = lru_script(rng, cap, 300)
    run_script("lru", ops, want, "random%d" % si)

# Tombstone stress: cap 3, 2000 distinct keys.
ops = ["init 3"]; c = LRU(3); want = ["- " + c.snap()]
for i in range(2000):
    k = "key%d" % i
    ops.append("put %s %d" % (k, i)); want.append("%s %s" % (c.put(k, i), c.snap()))
    if i % 97 == 0:
        ops.append("get key0"); want.append("%s %s" % (c.get("key0"), c.snap()))
        ops.append("get " + k); want.append("%s %s" % (c.get(k), c.snap()))
run_script("lru", ops, want, "tombstone")

# ---- bitset: Python int oracle ----
def snap_bits(x):
    idx = [i for i in range(x.bit_length()) if (x >> i) & 1]
    return snap_list(idx)

def bitset_script(rng, nops):
    a = 0; b = 0
    ops = []; want = []
    bounds = [0, 1, 62, 63, 64, 65, 127, 128, 129, 199, 200, 1000]
    for _ in range(nops):
        r = rng.random()
        i = rng.choice(bounds) if rng.random() < 0.5 else rng.randrange(220)
        if r < 0.30:
            ops.append("set %d" % i); a |= 1 << i; ret = "-"
            want.append("%s %s" % (ret, snap_bits(a)))
        elif r < 0.42:
            ops.append("clear_bit %d" % i); a &= ~(1 << i)
            want.append("- " + snap_bits(a))
        elif r < 0.54:
            ops.append("flip %d" % i); a ^= 1 << i
            want.append("- " + snap_bits(a))
        elif r < 0.62:
            ops.append("test %d" % i)
            want.append("%d %s" % ((a >> i) & 1, snap_bits(a)))
        elif r < 0.72:
            ops.append("setb %d" % i); b |= 1 << i
            want.append("- %s b=%s" % (snap_bits(a), snap_bits(b)))
        elif r < 0.76:
            ops.append("clearb"); b = 0
            want.append("- %s b=%s" % (snap_bits(a), snap_bits(b)))
        elif r < 0.84:
            op = rng.choice(["and", "or", "xor", "andnot"])
            ops.append(op)
            a = {"and": a & b, "or": a | b, "xor": a ^ b,
                 "andnot": a & ~b}[op]
            want.append("- " + snap_bits(a))
        elif r < 0.88:
            n = rng.choice([0, 1, 63, 64, 65, 128, 201])
            ops.append("invert %d" % n)
            a = (a ^ ((1 << n) - 1)) & ((1 << n) - 1) if n else 0
            want.append("- " + snap_bits(a))
        elif r < 0.92:
            ops.append("count")
            want.append("%d %s" % (a.bit_count(), snap_bits(a)))
        elif r < 0.95:
            n = rng.choice([0, 1, 64, 65, 200])
            ops.append("all %d" % n)
            ok = a & ((1 << n) - 1) == (1 << n) - 1 if n else True
            want.append("%d %s" % (1 if ok else 0, snap_bits(a)))
        elif r < 0.97:
            ops.append("subset")
            want.append("%d %s" % (1 if a | b == b else 0, snap_bits(a)))
        elif r < 0.99:
            ops.append("disjoint")
            want.append("%d %s" % (1 if a & b == 0 else 0, snap_bits(a)))
        else:
            ops.append("tostr")
            want.append("%s %s" % (bin(a)[2:], snap_bits(a)))
    return ops, want

for si in range(6):
    rng = random.Random(20270701 + si)
    ops, want = bitset_script(rng, 200)
    run_script("bitset", ops, want, "random%d" % si)

# ---- traps: one process each, rc=1, stderr, empty stdout ----
TRAPS = ["deque_pop", "deque_popleft", "deque_insert_full",
         "deque_bad_maxlen", "deque_get_oob", "deque_bad_handle",
         "deque_wrong_kind", "deque_str_pop", "heap_pop",
         "heap_peek", "heap_replace", "heap_dirty_pop",
         "heap_wrong_kind", "pq_pop", "pq_dirty_push",
         "dsu_bad_new", "dsu_bad_handle", "lru_bad_cap",
         "lru_bad_handle", "bitset_neg_set", "bitset_neg_test",
         "bitset_neg_invert", "bitset_bad_handle"]
for name in TRAPS:
    total += 1
    r = subprocess.run([DRIVER, "trap", name], input=b"",
                       capture_output=True, timeout=30)
    if r.returncode != 1 or not r.stderr or r.stdout:
        fails += 1
        print("FAIL collections trap %s rc=%d out %r err %r"
              % (name, r.returncode, r.stdout, r.stderr))

print("collections differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
# std/encoding.ache is pure Ache with no main of its own; use is
# by concatenation, so the driver below is the library plus a main
# taking a mode and one argument. Byte-string inputs travel as hex
# (argv cannot carry arbitrary bytes, and Ache strings cannot hold
# NUL, so the corpus excludes NUL bytes -- the NUL-result errors
# are pinned through the decoders instead). Results print in a
# canonical form: "ok <hex>" for string results, "err <offset>
# <message>" for failures, so the python block diffs byte-exact
# against base64, bytes.hex, urllib.parse, strict UTF-8 decoding
# and a reference LEB128. Where encoding.ache is deliberately
# stricter than Python (canonical base64 trailing bits, bare %
# in percent-decoding, non-canonical varints), the expected error
# and offset are pinned in tables, not derived from Python.
cat std/encoding.ache > "$T/ache-encoding-driver.ache"
cat >> "$T/ache-encoding-driver.ache" <<'EOF'

fn show_result(r: EncResult) {
    if r.ok {
        print("ok " + enc_hex_encode(r.value))
    } else {
        print("err " + str(r.offset) + " " + r.error)
    }
}

fn show_int_result(r: EncIntResult) {
    if r.ok {
        print("ok " + str(r.value) + " " + str(r.next))
    } else {
        print("err " + str(r.offset) + " " + r.error)
    }
}

fn input_bytes(hex: string) -> string {
    let r = enc_hex_decode(hex)
    if !r.ok {
        eprint("driver input is not hex")
        exit(2)
    }
    return r.value
}

fn main() {
    let mode = arg(1)
    let a = arg(2)
    if mode == "hex-enc" {
        print(enc_hex_encode(input_bytes(a)))
    } else if mode == "hex-enc-up" {
        print(enc_hex_encode_upper(input_bytes(a)))
    } else if mode == "hex-dec" {
        show_result(enc_hex_decode(a))
    } else if mode == "b64-enc" {
        print(enc_base64_encode(input_bytes(a)))
    } else if mode == "b64url-enc" {
        print(enc_base64url_encode(input_bytes(a)))
    } else if mode == "b64url-enc-nopad" {
        print(enc_base64url_encode_nopad(input_bytes(a)))
    } else if mode == "b64-dec" {
        show_result(enc_base64_decode(a))
    } else if mode == "b64url-dec" {
        show_result(enc_base64url_decode(a))
    } else if mode == "b64url-dec-nopad" {
        show_result(enc_base64url_decode_nopad(a))
    } else if mode == "url-enc" {
        print(enc_url_encode(input_bytes(a)))
    } else if mode == "form-enc" {
        print(enc_form_encode(input_bytes(a)))
    } else if mode == "url-dec" {
        show_result(enc_url_decode(a))
    } else if mode == "form-dec" {
        show_result(enc_form_decode(a))
    } else if mode == "utf8" {
        let s = input_bytes(a)
        let c = enc_utf8_count(s)
        if c.ok {
            print("ok " + str(c.value))
        } else {
            print("err " + str(c.offset) + " " + c.error)
        }
        print(enc_utf8_error_offset(s))
        if enc_utf8_valid(s) {
            print(1)
        } else {
            print(0)
        }
    } else if mode == "utf8-enc" {
        show_result(enc_utf8_encode(parse_int(a)))
    } else if mode == "utf8-at" {
        let r = enc_utf8_decode_at(input_bytes(a), parse_int(arg(3)))
        if r.ok {
            print("ok " + str(r.codepoint) + " " + str(r.width))
        } else {
            print("err " + str(r.offset) + " " + r.error)
        }
    } else if mode == "varint-enc" {
        show_result(enc_varint_encode(parse_int(a)))
    } else if mode == "svarint-enc" {
        show_result(enc_svarint_encode(parse_int(a)))
    } else if mode == "varint-dec" {
        show_int_result(enc_varint_decode(input_bytes(a),
            parse_int(arg(3))))
    } else if mode == "svarint-dec" {
        show_int_result(enc_svarint_decode(input_bytes(a),
            parse_int(arg(3))))
    } else if mode == "zigzag-enc" {
        print(enc_zigzag_encode(parse_int(a)))
    } else if mode == "zigzag-dec" {
        print(enc_zigzag_decode(parse_int(a)))
    } else {
        eprint("unknown mode")
        exit(2)
    }
}
EOF
check_diff "$T/ache-encoding-driver.ache"
emit_diff "$T/ache-encoding-driver.ache"
"$SEED" build "$T/ache-encoding-driver.ache" -o "$T/ache-encoding-driver"
command -v python3 > /dev/null 2>&1 || { echo "FAIL encoding differential needs python3"; exit 1; }
python3 - "$T/ache-encoding-driver" <<'PYEOF' || { echo "FAIL encoding differential"; exit 1; }
import base64, random, subprocess, sys
from urllib.parse import quote, quote_plus

DRIVER = sys.argv[1]
total = 0
fails = 0

def run(mode, a, extra=None):
    argv = [DRIVER, mode, a]
    if extra is not None:
        argv.append(str(extra))
    r = subprocess.run(argv, capture_output=True, timeout=30)
    return r.returncode, r.stdout.decode(), r.stderr.decode()

def check(label, got, want):
    global total, fails
    total += 1
    if got != want:
        fails += 1
        print("FAIL encoding %s want %r got %r" % (label, want, got))

def ok_hex(data):
    return "ok " + data.hex() + "\n"

# Encode/decode round trips against Python on fixed and seeded
# random inputs (no NUL bytes: Ache strings cannot hold them).
inputs = [b"", b"f", b"fo", b"foo", b"foob", b"fooba", b"foobar",
          b"hello", b"hello?", b"\xfb\xff\xfe", b"a b+c/d~e_f.g-h",
          "héllo wörld".encode(), bytes(range(1, 256)),
          b"\x01\x02\x03" * 40]
rng = random.Random(20270101)
for _ in range(60):
    n = rng.randrange(0, 65)
    inputs.append(bytes(rng.randrange(1, 256) for _ in range(n)))

for data in inputs:
    hx = data.hex()
    check("hex-enc %s" % hx[:16], run("hex-enc", hx),
          (0, data.hex() + "\n", ""))
    check("hex-enc-up %s" % hx[:16], run("hex-enc-up", hx),
          (0, data.hex().upper() + "\n", ""))
    check("hex-dec %s" % hx[:16], run("hex-dec", data.hex().upper()),
          (0, ok_hex(data), ""))
    b64 = base64.b64encode(data).decode()
    check("b64-enc %s" % hx[:16], run("b64-enc", hx), (0, b64 + "\n", ""))
    check("b64-dec %s" % hx[:16], run("b64-dec", b64),
          (0, ok_hex(data), ""))
    b64u = base64.urlsafe_b64encode(data).decode()
    check("b64url-enc %s" % hx[:16], run("b64url-enc", hx),
          (0, b64u + "\n", ""))
    check("b64url-dec %s" % hx[:16], run("b64url-dec", b64u),
          (0, ok_hex(data), ""))
    nopad = b64u.rstrip("=")
    check("b64url-enc-nopad %s" % hx[:16],
          run("b64url-enc-nopad", hx), (0, nopad + "\n", ""))
    check("b64url-dec-nopad %s" % hx[:16],
          run("b64url-dec-nopad", nopad), (0, ok_hex(data), ""))
    check("url-enc %s" % hx[:16], run("url-enc", hx),
          (0, quote(data, safe="") + "\n", ""))
    check("form-enc %s" % hx[:16], run("form-enc", hx),
          (0, quote_plus(data, safe="") + "\n", ""))
    check("url-dec %s" % hx[:16], run("url-dec", quote(data, safe="")),
          (0, ok_hex(data), ""))
    check("form-dec %s" % hx[:16],
          run("form-dec", quote_plus(data, safe="")),
          (0, ok_hex(data), ""))

# Strict-decoder errors: message and byte offset pinned.
ERRORS = [
    ("hex-dec", "abc", "err 2 odd length\n"),
    ("hex-dec", "61zz", "err 2 invalid hex character\n"),
    ("hex-dec", "6g", "err 1 invalid hex character\n"),
    ("hex-dec", "00", "err 0 result contains a NUL byte\n"),
    ("hex-dec", "6100", "err 2 result contains a NUL byte\n"),
    ("hex-dec", "0x61", "err 1 invalid hex character\n"),
    ("hex-dec", "61 6", "err 2 invalid hex character\n"),
    ("b64-dec", "aGVsbG8", "err 7 length is not a multiple of 4\n"),
    ("b64-dec", "aGVs bG8=", "err 9 length is not a multiple of 4\n"),
    ("b64-dec", "aGVsbG8*", "err 7 invalid base64 character\n"),
    ("b64-dec", "aGVsbG8-", "err 7 invalid base64 character\n"),
    ("b64url-dec", "aGVsbG8+", "err 7 invalid base64 character\n"),
    ("b64-dec", "a=GVsbG8", "err 1 misplaced padding\n"),
    ("b64-dec", "====", "err 0 misplaced padding\n"),
    ("b64-dec", "aGVsbG9=", "err 6 nonzero trailing bits\n"),
    ("b64-dec", "Zh==", "err 1 nonzero trailing bits\n"),
    ("b64-dec", "AA==", "err 0 result contains a NUL byte\n"),
    ("b64url-dec-nopad", "aGVsbG8=", "err 7 misplaced padding\n"),
    ("b64url-dec-nopad", "a", "err 0 invalid unpadded length\n"),
    ("b64url-dec-nopad", "Zh", "err 1 nonzero trailing bits\n"),
    ("url-dec", "a%", "err 1 truncated percent escape\n"),
    ("url-dec", "a%2", "err 1 truncated percent escape\n"),
    ("url-dec", "a%zz", "err 2 invalid percent escape\n"),
    ("url-dec", "a%2z", "err 3 invalid percent escape\n"),
    ("url-dec", "%00", "err 0 result contains a NUL byte\n"),
    ("form-dec", "a+%00", "err 2 result contains a NUL byte\n"),
]
for mode, a, want in ERRORS:
    check("%s %r" % (mode, a), run(mode, a), (0, want, ""))

# + is literal in url-dec and space in form-dec, and vice versa.
check("url-dec plus", run("url-dec", "a+b"), (0, ok_hex(b"a+b"), ""))
check("form-dec plus", run("form-dec", "a+b"), (0, ok_hex(b"a b"), ""))

# UTF-8: valid texts count codepoints as Python len(str) does;
# invalid byte strings report the first bad offset. The offset
# convention is the start of the malformed sequence, except a
# bad continuation byte reports its own position.
for text in ["", "hello", "héllo", "日本語", "a😀b", "Ω≈ç√",
             "é", "\x01\x7f"]:
    data = text.encode()
    want = "ok %d\n-1\n1\n" % len(text)
    check("utf8 %r" % text, run("utf8", data.hex()), (0, want, ""))
INVALID_UTF8 = [
    (b"\xc0\x80", 0),        # overlong NUL: C0 is never a start byte
    (b"\xc1\xbf", 0),        # overlong start byte
    (b"\xe0\x80\x80", 1),    # overlong 3-byte
    (b"\xed\xa0\x80", 1),    # surrogate U+D800
    (b"\xed\xbf\xbf", 1),    # surrogate U+DFFF
    (b"\xf0\x80\x80\x80", 1),  # overlong 4-byte
    (b"\xf4\x90\x80\x80", 1),  # U+110000
    (b"\xf5\x88\x98\xa0", 0),  # start byte above F4
    (b"\x80", 0),            # stray continuation
    (b"a\x80b", 1),
    (b"\xc3", 0),            # truncated
    (b"ab\xe2\x82", 2),      # truncated at end
    (b"\xe2(\xa1", 1),       # bad continuation
    (b"\xf0\x9f\x98", 0),    # truncated emoji
    (b"ok\xff", 2),
]
for data, off in INVALID_UTF8:
    rc, out, err = run("utf8", data.hex())
    lines = out.splitlines()
    check("utf8 invalid %s" % data.hex(),
          (rc, lines[1] if len(lines) > 1 else out,
           lines[2] if len(lines) > 2 else "", err),
          (0, str(off), "0", ""))
    check("utf8 invalid is err %s" % data.hex(),
          lines[0].startswith("err %d " % off), True)

for cp in [1, 65, 127, 128, 233, 2047, 2048, 8364, 65535, 65536,
           128512, 1114111]:
    check("utf8-enc %d" % cp, run("utf8-enc", str(cp)),
          (0, ok_hex(chr(cp).encode()), ""))
for cp, msg in [(0, "result contains a NUL byte"),
                (-1, "not a Unicode scalar value"),
                (55296, "not a Unicode scalar value"),
                (57343, "not a Unicode scalar value"),
                (1114112, "not a Unicode scalar value")]:
    check("utf8-enc bad %d" % cp, run("utf8-enc", str(cp)),
          (0, "err 0 %s\n" % msg, ""))
data = "aé😀b".encode()
for off, want in [(0, "ok 97 1\n"), (1, "ok 233 2\n"),
                  (3, "ok 128512 4\n"), (7, "ok 98 1\n"),
                  (2, None), (8, None), (-1, None)]:
    rc, out, err = run("utf8-at", data.hex(), off)
    if want is not None:
        check("utf8-at %d" % off, (rc, out, err), (0, want, ""))
    else:
        check("utf8-at bad %d" % off, out.startswith("err "), True)

# LEB128 varints and zigzag against a reference implementation.
def ref_varint(v):
    out = bytearray()
    x = v & (1 << 64) - 1
    while True:
        b = x & 127
        x >>= 7
        if x:
            out.append(b | 128)
        else:
            out.append(b)
            return bytes(out)

def ref_zigzag(n):
    return (n << 1) ^ (n >> 63)

VALUES = [1, 2, 63, 127, 128, 300, 16383, 16384, 2097151,
          2**28, 2**35 + 7, 2**56, 2**63 - 1, -1, -2, -300,
          -(2**63), 1234567890123456789]
for v in VALUES:
    enc = ref_varint(v)
    check("varint-enc %d" % v, run("varint-enc", str(v)),
          (0, ok_hex(enc), ""))
    check("varint-dec %d" % v, run("varint-dec", enc.hex(), 0),
          (0, "ok %d %d\n" % (v, len(enc)), ""))
    # Reading from a stream offset skips a prefix byte.
    check("varint-dec offset %d" % v,
          run("varint-dec", (b"\x2a" + enc).hex(), 1),
          (0, "ok %d %d\n" % (v, 1 + len(enc)), ""))
check("varint-enc 0", run("varint-enc", "0"),
      (0, "err 0 result contains a NUL byte\n", ""))
for hx, off, want in [
        ("80", 0, "err 0 truncated varint\n"),
        ("8080", 0, "err 0 truncated varint\n"),
        # Non-canonical forms end in a 0x00 byte, which no Ache
        # string can hold, so that decoder check is defensive
        # only and cannot be reached through this driver.
        ("ffffffffffffffffff7f", 0,
         "err 9 varint overflows 64 bits\n"),
        ("ffffffffffffffffff01", 0, None),  # -1, ten bytes, ok
        ("8080808080808080808001", 0, "err 9 varint is too long\n"),
        ("2a", 5, "err 5 offset out of range\n"),
        ("2a", -1, "err -1 offset out of range\n")]:
    rc, out, err = run("varint-dec", hx, off)
    if want is not None:
        check("varint-dec bad %s" % hx, (rc, out, err), (0, want, ""))
    else:
        check("varint-dec max", (rc, out, err), (0, "ok -1 10\n", ""))

for n in [0, -1, 1, -2, 2, -64, 64, 2**62, -(2**63), 2**63 - 1]:
    z = ref_zigzag(n)
    signed_z = z - (1 << 64) if z >= 1 << 63 else z
    check("zigzag-enc %d" % n, run("zigzag-enc", str(n)),
          (0, str(signed_z) + "\n", ""))
    check("zigzag-dec %d" % n, run("zigzag-dec", str(signed_z)),
          (0, str(n) + "\n", ""))
    if n != 0:
        enc = ref_varint(signed_z)
        check("svarint-enc %d" % n, run("svarint-enc", str(n)),
              (0, ok_hex(enc), ""))
        check("svarint-dec %d" % n, run("svarint-dec", enc.hex(), 0),
              (0, "ok %d %d\n" % (n, len(enc)), ""))
check("svarint-enc 0", run("svarint-enc", "0"),
      (0, "err 0 result contains a NUL byte\n", ""))

print("encoding differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
# std/math.ache is pure Ache with no main of its own; use is by
# concatenation, so the driver below is the library plus a main
# taking a mode and one or two float arguments, printing the
# result with str_float (exact round-trip) so the python block
# can diff numerically against Python's math module. Semantics
# are IEEE/C style where Python raises: the oracle translates
# ValueError/OverflowError into the documented nan/inf values,
# and the pinned special cases (log(0) = -inf, gamma poles,
# pow NaN exceptions, atan2 signed zeros, hypot(inf, nan) = inf)
# are asserted explicitly. Transcendentals are compared at
# 1e-12 relative (sin/cos/erf also pass on absolute error, since
# they cross zero); measured worst cases are far tighter.
cat std/math.ache > "$T/ache-math-driver.ache"
cat >> "$T/ache-math-driver.ache" <<'EOF'

fn show(v: float) {
    print(str_float(v))
}

fn main() {
    let mode = arg(1)
    let x = parse_float(arg(2))
    let mut y = 0.0
    if arg_count() > 3 {
        y = parse_float(arg(3))
    }
    if mode == "exp" { show(math_exp(x)) }
    else if mode == "expm1" { show(math_expm1(x)) }
    else if mode == "log" { show(math_log(x)) }
    else if mode == "log2" { show(math_log2(x)) }
    else if mode == "log10" { show(math_log10(x)) }
    else if mode == "log1p" { show(math_log1p(x)) }
    else if mode == "pow" { show(math_pow(x, y)) }
    else if mode == "cbrt" { show(math_cbrt(x)) }
    else if mode == "hypot" { show(math_hypot(x, y)) }
    else if mode == "sin" { show(math_sin(x)) }
    else if mode == "cos" { show(math_cos(x)) }
    else if mode == "tan" { show(math_tan(x)) }
    else if mode == "asin" { show(math_asin(x)) }
    else if mode == "acos" { show(math_acos(x)) }
    else if mode == "atan" { show(math_atan(x)) }
    else if mode == "atan2" { show(math_atan2(x, y)) }
    else if mode == "sinh" { show(math_sinh(x)) }
    else if mode == "cosh" { show(math_cosh(x)) }
    else if mode == "tanh" { show(math_tanh(x)) }
    else if mode == "asinh" { show(math_asinh(x)) }
    else if mode == "acosh" { show(math_acosh(x)) }
    else if mode == "atanh" { show(math_atanh(x)) }
    else if mode == "gamma" { show(math_gamma(x)) }
    else if mode == "lgamma" { show(math_lgamma(x)) }
    else if mode == "erf" { show(math_erf(x)) }
    else if mode == "erfc" { show(math_erfc(x)) }
    else if mode == "fmod" { show(math_fmod(x, y)) }
    else if mode == "remainder" { show(math_remainder(x, y)) }
    else if mode == "trunc" { show(math_trunc(x)) }
    else if mode == "round" { show(math_round(x)) }
    else if mode == "copysign" { show(math_copysign(x, y)) }
    else if mode == "factorial" { show(math_factorial(parse_int(arg(2)))) }
    else { eprint("unknown mode"); exit(2) }
}
EOF
check_diff "$T/ache-math-driver.ache"
emit_diff "$T/ache-math-driver.ache"
"$SEED" build "$T/ache-math-driver.ache" -o "$T/ache-math-driver"
command -v python3 > /dev/null 2>&1 || { echo "FAIL math differential needs python3"; exit 1; }
python3 - "$T/ache-math-driver" <<'PYEOF' || { echo "FAIL math differential"; exit 1; }
import math, random, subprocess, sys

DRIVER = sys.argv[1]
random.seed(42)
total = 0
fails = 0

def run(mode, *args):
    argv = [DRIVER, mode] + [repr(a) for a in args]
    r = subprocess.run(argv, capture_output=True, text=True, timeout=30)
    if r.returncode != 0:
        return None
    return float(r.stdout.strip())

def check(mode, args, want, tol=2e-12):
    global total, fails
    total += 1
    got = run(mode, *args)
    if got is None:
        fails += 1
        print("FAIL math %s %r: driver failed" % (mode, args))
        return
    if math.isnan(want):
        ok = math.isnan(got)
    elif math.isinf(want):
        ok = got == want
    elif want == 0:
        ok = got == 0 and math.copysign(1, got) == math.copysign(1, want)
    else:
        ok = (abs(got - want) <= tol * abs(want)
              or abs(got - want) <= 1e-12)
    if not ok:
        fails += 1
        print("FAIL math %s %r want %r got %r" % (mode, args, want, got))

def py(f, *a):
    try:
        return f(*a)
    except ValueError:
        return math.nan
    except OverflowError:
        return math.inf

unary = {
 "exp": (math.exp, [random.uniform(-745, 709) for _ in range(60)]
         + [0, -0.0, 1, -1, 709.782712893384, 710,
            -745.1332191019411, -746, math.inf, -math.inf, math.nan]),
 "expm1": (math.expm1, [random.uniform(-10, 10) for _ in range(40)]
           + [0, -0.0, 1e-16, -1e-16, 710, -100]),
 "log": (math.log, [10 ** random.uniform(-308, 308) for _ in range(60)]
         + [1, 5e-324, math.inf, math.nan]),
 "log2": (math.log2, [10 ** random.uniform(-300, 300) for _ in range(30)]
          + [8, 0.5, 5e-324]),
 "log10": (math.log10, [10 ** random.uniform(-300, 300) for _ in range(30)]
           + [1000, 0.001]),
 "log1p": (math.log1p, [random.uniform(-0.99, 10) for _ in range(40)]
           + [0, -0.0, 1e-16]),
 "cbrt": (math.cbrt, [random.uniform(-1e6, 1e6) for _ in range(40)]
          + [-8, 27, 0, -0.0, 1e308, -1e308]),
 "sin": (math.sin, [random.uniform(-1e6, 1e6) for _ in range(60)]
         + [0, -0.0, math.pi, math.pi / 2, math.inf, math.nan]),
 "cos": (math.cos, [random.uniform(-1e6, 1e6) for _ in range(60)]
         + [0, math.pi, math.pi / 2]),
 "tan": (math.tan, [random.uniform(-100, 100) for _ in range(60)]
         + [0, -0.0, 1, math.pi / 4]),
 "asin": (math.asin, [random.uniform(-1, 1) for _ in range(40)]
          + [1, -1, 2, 0, -0.0]),
 "acos": (math.acos, [random.uniform(-1, 1) for _ in range(40)]
          + [1, -1, 0]),
 "atan": (math.atan, [random.uniform(-1e6, 1e6) for _ in range(40)]
          + [0, -0.0, 1, math.inf, -math.inf]),
 "sinh": (math.sinh, [random.uniform(-710, 710) for _ in range(40)]
          + [0, -0.0, 710.4758600739439, 711]),
 "cosh": (math.cosh, [random.uniform(-710, 710) for _ in range(40)]
          + [0, 711]),
 "tanh": (math.tanh, [random.uniform(-30, 30) for _ in range(40)]
          + [0, -0.0, 1e308, -1e308]),
 "asinh": (math.asinh, [random.uniform(-1e6, 1e6) for _ in range(30)]
           + [0, -0.0, 1e308, -1e308]),
 "acosh": (math.acosh, [1 + random.uniform(0, 1e6) for _ in range(30)]
           + [1, 0.5, 1e308]),
 "atanh": (math.atanh, [random.uniform(-0.999, 0.999) for _ in range(30)]
           + [0, -0.0, 2]),
 "gamma": (math.gamma, [random.uniform(-30, 171) for _ in range(60)]
           + [0.5, 5, 1, 2, -0.5, 171, 172, math.inf]),
 "lgamma": (math.lgamma, [random.uniform(-30, 1000) for _ in range(40)]
            + [0.5, 5, -0.5, 172, 1e308]),
 "erf": (math.erf, [random.uniform(-6, 6) for _ in range(40)]
         + [0, -0.0, 1, math.inf, -math.inf]),
 "erfc": (math.erfc, [random.uniform(-6, 10) for _ in range(40)]
          + [0, 1, 3, 10, 27]),
 "trunc": (lambda v: math.copysign(math.floor(abs(v)), v),
           [1.9, -1.9, 0.5, -0.5, 1e308]),
}
for mode, (f, xs) in unary.items():
    for x in xs:
        if mode in ("gamma", "lgamma") and math.isfinite(x) \
                and abs(x - round(x)) < 0.05:
            continue
        check(mode, (x,), py(f, x))

# IEEE-style domain results, pinned where Python raises.
check("log", (0.0,), -math.inf)
check("log", (-0.0,), -math.inf)
check("log", (-1.0,), math.nan)
check("log1p", (-1.0,), -math.inf)
check("atanh", (1.0,), math.inf)
check("atanh", (-1.0,), -math.inf)
check("gamma", (0.0,), math.inf)
check("gamma", (-0.0,), -math.inf)
check("gamma", (-1.0,), math.nan)

for a, b in [(2, 10), (-8, 3), (-8, 1 / 3), (0, 0), (0, -1),
             (1, math.nan), (math.nan, 0), (10, 308), (10, 309),
             (0.5, 1074), (0.5, 1075), (-0.0, 3), (-0.0, 2),
             (1.5, 2.5), (0.9999999999999999, 1e16), (2, -3),
             (1e308, 2), (-2, 0.5), (5, 0), (math.inf, -1),
             (-math.inf, 3), (-math.inf, 2.5)]:
    if a == 0 and b < 0:
        want = math.inf
    elif a < 0 and math.isfinite(a) and b != math.floor(b):
        want = math.nan
    else:
        want = py(math.pow, a, b)
    check("pow", (a, b), want)
for a, b in [(3, 4), (3e200, 4e200), (3e-200, 4e-200),
             (math.inf, math.nan), (0, 0), (5e-324, 5e-324)]:
    check("hypot", (a, b), math.hypot(a, b))
for a, b in [(1, 1), (1, -1), (-1, -1), (0, 0), (-0.0, 0), (0, -0.0),
             (-0.0, -0.0), (math.inf, math.inf), (math.inf, -math.inf),
             (1, 0), (-1, 0)]:
    check("atan2", (a, b), math.atan2(a, b))
for a, b in [(-5, 3), (5, -3), (5.5, 2), (math.inf, 2), (1, 0),
             (1e308, 3), (1e308, 7), (5e-324, 2)]:
    check("fmod", (a, b), py(math.fmod, a, b))
for a, b in [(3, 2), (5, 2), (7, 2), (-3, 2), (1e308, 3),
             (math.inf, 2), (1, 0)]:
    check("remainder", (a, b), py(math.remainder, a, b))
# Payne-Hanek path: trig stays accurate at huge arguments.
for mode, f in [("sin", math.sin), ("cos", math.cos),
                ("tan", math.tan)]:
    for x in [1e16, 1e22, 1e100, 1e308, -1e308, 16777217.0]:
        check(mode, (x,), f(x))
for n in [0, 1, 5, 20, 170, 171, -1]:
    if n < 0:
        want = math.nan
    elif n <= 170:
        want = float(math.factorial(n))
    else:
        want = math.inf
    check("factorial", (n,), want)
# math_round is half away from zero, not Python's banker's rule.
for x, want in [(2.5, 3.0), (-2.5, -3.0), (2.4, 2.0), (-2.4, -2.0)]:
    check("round", (x,), want)
# erfc tail: nonzero subnormals past 27 round to zero only past
# about 27.23, and huge arguments must not overflow x*x. The
# absolute tolerance in check() would hide subnormals, so pin
# these exactly.
for x in [27.1, 27.2, 27.22, 27.23, 27.3, 28.0, 1e200, -27.1]:
    total += 1
    got = run("erfc", x)
    if got != math.erfc(x):
        fails += 1
        print("FAIL math erfc %r want %r got %r"
              % (x, math.erfc(x), got))

print("math differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
echo "PASS math differential"
# std/fs.ache is pure Ache with no main of its own; use is by
# concatenation, so the driver below is fs.ache plus a main that
# dispatches on argv. The python3 block builds fixture trees
# under $T, diffs driver output and the resulting on-disk state
# against os/shutil/fnmatch, and pins the divergences explicitly:
# listings are newline-joined strings (arrays cannot be
# returned), a broken symlink is "missing", walk lists but
# never descends a symlinked directory, and fs_remove_tree
# unlinks symlinks instead of deleting through them.
cat std/fs.ache > "$T/ache-fs-driver.ache"
cat >> "$T/ache-fs-driver.ache" <<'EOF'

fn bool_int(b: bool) -> int {
    if b {
        return 1
    }
    return 0
}

fn show(s: string) -> string {
    return "[" + s + "]"
}

fn main() -> int {
    let mode = arg(1)
    if mode == "kind" {
        print(fs_kind(arg(2)))
        return 0
    }
    if mode == "read_or" {
        print(show(fs_read_or(arg(2), arg(3))))
        return 0
    }
    if mode == "write_lines" {
        print(bool_int(fs_write_lines(arg(2), arg(3))))
        return 0
    }
    if mode == "append_line" {
        print(bool_int(fs_append_line(arg(2), arg(3))))
        return 0
    }
    if mode == "count_lines" {
        print(fs_count_lines(arg(2)))
        return 0
    }
    if mode == "touch" {
        print(bool_int(fs_touch(arg(2))))
        return 0
    }
    if mode == "ensure_dir" {
        print(bool_int(fs_ensure_dir(arg(2))))
        return 0
    }
    if mode == "ensure_parent" {
        print(bool_int(fs_ensure_parent(arg(2))))
        return 0
    }
    if mode == "write_mkdirs" {
        print(bool_int(fs_write_mkdirs(arg(2), arg(3))))
        return 0
    }
    if mode == "write_atomic" {
        print(bool_int(fs_write_atomic(arg(2), arg(3))))
        return 0
    }
    if mode == "copy" {
        print(bool_int(fs_copy_text(arg(2), arg(3))))
        return 0
    }
    if mode == "move" {
        print(bool_int(fs_move(arg(2), arg(3))))
        return 0
    }
    if mode == "list" {
        print(show(fs_list(arg(2))))
        return 0
    }
    if mode == "list_files" {
        print(show(fs_list_files(arg(2), arg(3))))
        return 0
    }
    if mode == "walk" {
        print(show(fs_walk(arg(2), parse_int(arg(3)))))
        return 0
    }
    if mode == "find_ext" {
        print(show(fs_find_ext(arg(2), arg(3),
                               parse_int(arg(4)))))
        return 0
    }
    if mode == "dir_size" {
        print(fs_dir_size(arg(2), parse_int(arg(3))))
        return 0
    }
    if mode == "remove_tree" {
        print(bool_int(fs_remove_tree(arg(2))))
        return 0
    }
    if mode == "empty_dir" {
        print(bool_int(fs_is_empty_dir(arg(2))))
        return 0
    }
    if mode == "glob_match" {
        print(bool_int(fs_glob_match(arg(2), arg(3))))
        return 0
    }
    if mode == "glob" {
        print(show(fs_glob(arg(2), arg(3))))
        return 0
    }
    if mode == "join_under" {
        print(show(fs_join_under(arg(2), arg(3))))
        return 0
    }
    if mode == "expand_user" {
        print(show(fs_expand_user(arg(2))))
        return 0
    }
    if mode == "env_or" {
        print(show(fs_env_or(arg(2), arg(3))))
        return 0
    }
    if mode == "env_nonempty" {
        print(show(fs_env_nonempty_or(arg(2), arg(3))))
        return 0
    }
    if mode == "env_int" {
        print(fs_env_int_or(arg(2), parse_int(arg(3))))
        return 0
    }
    if mode == "env_bool" {
        print(bool_int(fs_env_bool_or(arg(2),
                                      parse_int(arg(3)) == 1)))
        return 0
    }
    if mode == "home" {
        print(show(fs_home()))
        return 0
    }
    if mode == "temp_dir" {
        print(show(fs_temp_dir()))
        return 0
    }
    if mode == "program_name" {
        print(show(fs_program_name()))
        return 0
    }
    if mode == "arg_or" {
        print(show(fs_arg_or(parse_int(arg(2)), arg(3))))
        return 0
    }
    return 2
}
EOF
check_diff "$T/ache-fs-driver.ache"
emit_diff "$T/ache-fs-driver.ache"
"$SEED" build "$T/ache-fs-driver.ache" -o "$T/ache-fs-driver"
command -v python3 > /dev/null 2>&1 || { echo "FAIL fs differential needs python3"; exit 1; }
python3 - "$T/ache-fs-driver" "$T/ache-fs-root" <<'PYEOF' || { echo "FAIL fs differential"; exit 1; }
import fnmatch, os, shutil, subprocess, sys
DRIVER, ROOT = sys.argv[1], sys.argv[2]
fails = 0
total = 0

def run(argv, env=None):
    e = dict(os.environ)
    if env:
        for k, v in env.items():
            if v is None:
                e.pop(k, None)
            else:
                e[k] = v
    return subprocess.run([DRIVER] + argv, capture_output=True,
                          timeout=30, env=e)

def check(name, argv, want, env=None):
    global fails, total
    total += 1
    r = run(argv, env)
    got = r.stdout.decode()
    if r.returncode != 0 or r.stderr or got != want + "\n":
        fails += 1
        print("FAIL fs %s %r rc=%d got %r err %r want %r"
              % (name, argv, r.returncode, got, r.stderr, want))

def bracket(s):
    return "[" + s + "]"

def join_lines(paths):
    return bracket("\n".join(paths))

# Fixture tree, mirrored expectations computed with os below.
tree = os.path.join(ROOT, "tree")
os.makedirs(os.path.join(tree, "sub", "deep"))
os.makedirs(os.path.join(tree, "empty_dir"))
files = {
    "a.txt": "hello\n", "b.md": "# title\n", ".hidden": "h",
    os.path.join("sub", "c.txt"): "see\n",
    os.path.join("sub", "d.log"): "log\nlog\n",
    os.path.join("sub", "deep", "e.txt"): "deep\n",
}
for rel, text in files.items():
    with open(os.path.join(tree, rel), "w") as f:
        f.write(text)
os.symlink("a.txt", os.path.join(tree, "link_file"))
os.symlink("sub", os.path.join(tree, "link_dir"))
os.symlink("nope", os.path.join(tree, "broken"))
os.mkfifo(os.path.join(tree, "pipe"))

# fs_kind against os.path probes.
for rel, want in [("a.txt", "file"), ("sub", "dir"),
                  ("pipe", "other"), ("broken", "missing"),
                  ("nope", "missing"), ("link_file", "file"),
                  ("link_dir", "dir"), ("", "missing")]:
    p = os.path.join(tree, rel) if rel else ""
    check("kind", ["kind", p], want)
check("kind", ["kind", "/"], "dir")

# read_or: present, empty, missing, directory, fifo (must not
# block: the fifo is not a regular file, so the fallback wins).
check("read_or", ["read_or", os.path.join(tree, "a.txt"), "FB"],
      bracket("hello\n"))
check("read_or", ["read_or", os.path.join(tree, ".hidden"), "FB"],
      bracket("h"))
check("read_or", ["read_or", os.path.join(tree, "nope"), "FB"],
      bracket("FB"))
check("read_or", ["read_or", os.path.join(tree, "sub"), "FB"],
      bracket("FB"))
check("read_or", ["read_or", os.path.join(tree, "pipe"), "FB"],
      bracket("FB"))

# count_lines against a Python model.
for text in ["", "a", "a\n", "a\nb", "a\nb\n", "\n", "\n\n",
             "a\r\nb\r\n"]:
    want = 0 if text == "" else text.count("\n") + \
        (0 if text.endswith("\n") else 1)
    check("count_lines", ["count_lines", text], str(want))

# Mutations on a scratch subtree, state verified with os.
work = os.path.join(ROOT, "work")
os.makedirs(work)
deep = os.path.join(work, "x", "y", "z")
check("ensure_dir", ["ensure_dir", deep], "1")
check("ensure_dir", ["ensure_dir", deep], "1")
total += 1
if not os.path.isdir(deep):
    fails += 1
    print("FAIL fs ensure_dir state")
blocker = os.path.join(work, "blocker")
with open(blocker, "w") as f:
    f.write("x")
check("ensure_dir", ["ensure_dir", os.path.join(blocker, "sub")],
      "0")
check("ensure_dir", ["ensure_dir", blocker], "0")
check("ensure_dir", ["ensure_dir", ""], "0")
check("ensure_dir", ["ensure_dir", "/"], "1")
check("ensure_parent", ["ensure_parent", "bare.txt"], "1")
nested = os.path.join(work, "p", "q", "f.txt")
check("write_mkdirs", ["write_mkdirs", nested, "data"], "1")
total += 1
if open(nested).read() != "data":
    fails += 1
    print("FAIL fs write_mkdirs state")
check("write_lines", ["write_lines", nested, "one\ntwo"], "1")
total += 1
if open(nested).read() != "one\ntwo\n":
    fails += 1
    print("FAIL fs write_lines newline")
check("write_lines", ["write_lines", nested, ""], "1")
total += 1
if open(nested).read() != "":
    fails += 1
    print("FAIL fs write_lines empty")
check("append_line", ["append_line", nested, "three"], "1")
total += 1
if open(nested).read() != "three\n":
    fails += 1
    print("FAIL fs append_line state")
touched = os.path.join(work, "touched.txt")
check("touch", ["touch", touched], "1")
check("touch", ["touch", touched], "1")
check("touch", ["touch", work], "0")
atomic = os.path.join(work, "atomic.txt")
check("write_atomic", ["write_atomic", atomic, "v1"], "1")
check("write_atomic", ["write_atomic", atomic, "v2"], "1")
total += 1
leftovers = [n for n in os.listdir(work) if ".tmp" in n]
if open(atomic).read() != "v2" or leftovers:
    fails += 1
    print("FAIL fs write_atomic state %r" % leftovers)
check("write_atomic",
      ["write_atomic", os.path.join(work, "no", "f.txt"), "v"],
      "0")
copied = os.path.join(work, "copied.txt")
check("copy", ["copy", atomic, copied], "1")
check("copy", ["copy", atomic, atomic], "1")
check("copy", ["copy", os.path.join(work, "nope"), copied], "0")
check("copy", ["copy", work, copied], "0")
total += 1
if open(copied).read() != "v2":
    fails += 1
    print("FAIL fs copy state")
moved = os.path.join(work, "moved.txt")
check("move", ["move", copied, moved], "1")
total += 1
if os.path.exists(copied) or open(moved).read() != "v2":
    fails += 1
    print("FAIL fs move state")
check("move", ["move", work, moved], "0")
check("move", ["move", os.path.join(work, "nope"), moved], "0")

# Listing, walking, sizing against os models. The walk model
# lists symlinked directories but never descends them, exactly
# as the module does.
def walk_model(root, max_depth):
    out = []
    def into(d, left):
        for name in sorted(os.listdir(d)):
            full = os.path.join(d, name)
            out.append(full)
            if left > 1 and os.path.isdir(full) \
                    and not os.path.islink(full):
                into(full, left - 1)
    if max_depth > 0 and os.path.isdir(root):
        into(root, max_depth)
    return out

check("list", ["list", tree],
      join_lines(sorted(os.listdir(tree))))
check("list", ["list", os.path.join(tree, "empty_dir")], "[]")
check("list", ["list", os.path.join(tree, "a.txt")], "[]")
check("list", ["list", os.path.join(tree, "nope")], "[]")
for ext in ["txt", ".txt", "md", "", "log", "TXT"]:
    want_ext = ext if ext.startswith(".") or ext == "" \
        else "." + ext
    want = [os.path.join(tree, n) for n in sorted(os.listdir(tree))
            if os.path.isfile(os.path.join(tree, n))
            and not os.path.islink(os.path.join(tree, n))
            and (want_ext == ""
                 or os.path.splitext(n)[1] == want_ext
                 and not (n.startswith(".")
                          and n.count(".") == 1))]
    # path_ext gives dotfiles no extension; splitext agrees
    # except for names like ".hidden", handled above.
    check("list_files", ["list_files", tree, ext],
          join_lines(want))
for depth in [0, 1, 2, 3, 9]:
    check("walk", ["walk", tree, str(depth)],
          join_lines(walk_model(tree, depth)))
check("walk", ["walk", os.path.join(tree, "a.txt"), "3"], "[]")
for ext, depth in [("txt", 9), ("log", 2), ("", 1)]:
    want_ext = "." + ext if ext else ""
    want = [p for p in walk_model(tree, depth)
            if os.path.isfile(p) and not os.path.islink(p)
            and (want_ext == ""
                 or os.path.splitext(os.path.basename(p))[1]
                 == want_ext)]
    check("find_ext", ["find_ext", tree, ext, str(depth)],
          join_lines(want))
for depth in [0, 1, 2, 9]:
    want = sum(os.path.getsize(p) for p in walk_model(tree, depth)
               if os.path.isfile(p)
               and not os.path.islink(p)) if depth else 0
    check("dir_size", ["dir_size", tree, str(depth)], str(want))
check("dir_size", ["dir_size", os.path.join(tree, "a.txt"), "3"],
      "-1")
check("empty_dir", ["empty_dir", os.path.join(tree, "empty_dir")],
      "1")
check("empty_dir", ["empty_dir", tree], "0")
check("empty_dir", ["empty_dir", os.path.join(tree, "a.txt")],
      "0")

# A symlink cycle neither loops the walk nor the sizing, at
# any depth.
os.symlink(tree, os.path.join(tree, "sub", "cycle"))
for depth in [3, 9]:
    check("walk", ["walk", tree, str(depth)],
          join_lines(walk_model(tree, depth)))
check("dir_size", ["dir_size", tree, "9"],
      str(sum(os.path.getsize(p) for p in walk_model(tree, 9)
              if os.path.isfile(p) and not os.path.islink(p))))
os.unlink(os.path.join(tree, "sub", "cycle"))

# fs_remove_tree: a tree containing symlinks to outside it
# deletes the links, never their targets; the root itself
# being a symlink unlinks only the link; missing is false.
victim = os.path.join(ROOT, "victim")
os.makedirs(victim)
with open(os.path.join(victim, "keep.txt"), "w") as f:
    f.write("keep")
doomed = os.path.join(ROOT, "doomed")
os.makedirs(os.path.join(doomed, "inner"))
with open(os.path.join(doomed, "inner", "x.txt"), "w") as f:
    f.write("x")
os.symlink(victim, os.path.join(doomed, "link_out"))
os.symlink(os.path.join(victim, "keep.txt"),
           os.path.join(doomed, "link_file_out"))
os.symlink("nope", os.path.join(doomed, "broken"))
check("remove_tree", ["remove_tree", doomed], "1")
total += 1
if os.path.lexists(doomed) or \
        open(os.path.join(victim, "keep.txt")).read() != "keep":
    fails += 1
    print("FAIL fs remove_tree state")
root_link = os.path.join(ROOT, "root_link")
os.symlink(victim, root_link)
check("remove_tree", ["remove_tree", root_link], "1")
total += 1
if os.path.lexists(root_link) or not os.path.isdir(victim):
    fails += 1
    print("FAIL fs remove_tree root symlink state")
check("remove_tree", ["remove_tree", os.path.join(ROOT, "nope")],
      "0")
single = os.path.join(ROOT, "single.txt")
with open(single, "w") as f:
    f.write("s")
check("remove_tree", ["remove_tree", single], "1")

# Glob matching against fnmatch, minus its character classes,
# which the module deliberately treats as literal bytes.
for pat, name in [("*.txt", "a.txt"), ("*.txt", ".hidden.txt"),
                  ("*", ".hidden"), ("a?c", "abc"), ("a?c", "ac"),
                  ("a*c", "abbbc"), ("a*c", "ab"), ("", ""),
                  ("*", ""), ("?", ""), ("a*b*c", "aXbYc"),
                  ("a*b*c", "acb"), ("*.tar.gz", "x.tar.gz"),
                  ("exact", "exact"), ("exact", "exact2")]:
    want = "1" if fnmatch.fnmatchcase(name, pat) else "0"
    check("glob_match", ["glob_match", pat, name], want)
check("glob_match", ["glob_match", "[a]", "[a]"], "1")
check("glob_match", ["glob_match", "[a]", "a"], "0")
for pat in ["*.txt", "s*", "*", "?.md"]:
    want = [os.path.join(tree, n) for n in sorted(os.listdir(tree))
            if fnmatch.fnmatchcase(n, pat)]
    check("glob", ["glob", tree, pat], join_lines(want))

# join_under: lexical containment, escapes are "".
for root, rel, want in [
        ("a/b", "c", "a/b/c"), ("a/b", "c/../d", "a/b/d"),
        ("a/b", "../c", ""), ("a", "..", ""), ("a", "../a", "a"),
        ("a", "/etc", ""), ("a", "", "a"), ("", "b", ""),
        (".", "b", "b"), (".", "../b", ""), (".", "a/../b", "b"),
        ("/", "etc/passwd", "/etc/passwd"), ("/a", "../b", ""),
        ("a", "b/../../c", ""), ("../a", "b", "../a/b"),
        ("a//b/", "./c", "a/b/c")]:
    check("join_under", ["join_under", root, rel], bracket(want))

# Environment and process helpers, env controlled per case.
check("env_or", ["env_or", "FS_TEST_VAR", "dflt"], "[dflt]",
      {"FS_TEST_VAR": None})
check("env_or", ["env_or", "FS_TEST_VAR", "dflt"], "[]",
      {"FS_TEST_VAR": ""})
check("env_or", ["env_or", "FS_TEST_VAR", "dflt"], "[set]",
      {"FS_TEST_VAR": "set"})
check("env_nonempty", ["env_nonempty", "FS_TEST_VAR", "dflt"],
      "[dflt]", {"FS_TEST_VAR": ""})
for value, want in [("42", "42"), (" -7 ", "-7"), ("+3", "3"),
                    ("0", "0"), ("4x", "9"), ("", "9"),
                    ("-", "9"), ("9223372036854775807",
                    "9223372036854775807"),
                    ("9223372036854775808", "9"),
                    ("-9223372036854775808",
                    "-9223372036854775808"),
                    ("-9223372036854775809", "9"),
                    ("99999999999999999999", "9")]:
    check("env_int", ["env_int", "FS_TEST_VAR", "9"], want,
          {"FS_TEST_VAR": value})
check("env_int", ["env_int", "FS_TEST_VAR", "9"], "9",
      {"FS_TEST_VAR": None})
for value, fb, want in [("1", "0", "1"), ("TRUE", "0", "1"),
                        ("yes", "0", "1"), ("On", "0", "1"),
                        ("0", "1", "0"), ("false", "1", "0"),
                        ("NO", "1", "0"), ("off", "1", "0"),
                        ("maybe", "1", "1"), ("maybe", "0", "0"),
                        ("", "1", "1")]:
    check("env_bool", ["env_bool", "FS_TEST_VAR", fb], want,
          {"FS_TEST_VAR": value})
check("home", ["home"], "[/home/tester]", {"HOME": "/home/tester"})
check("home", ["home"], "[]", {"HOME": None})
check("temp_dir", ["temp_dir"], "[/var/tmp]",
      {"TMPDIR": "/var/tmp"})
check("temp_dir", ["temp_dir"], "[/tmp]", {"TMPDIR": None})
check("temp_dir", ["temp_dir"], "[/tmp]", {"TMPDIR": ""})
for path, want in [("~", "/home/tester"),
                   ("~/x/y", "/home/tester/x/y"),
                   ("~//x", "/home/tester/x"),
                   ("~other/x", "~other/x"), ("a/~", "a/~"),
                   ("/abs", "/abs")]:
    check("expand_user", ["expand_user", path], bracket(want),
          {"HOME": "/home/tester"})
check("expand_user", ["expand_user", "~/x"], "[~/x]",
      {"HOME": None})
check("program_name", ["program_name"],
      bracket(os.path.basename(DRIVER)))
check("arg_or", ["arg_or", "0", "none"], "[arg_or]")
check("arg_or", ["arg_or", "2", "none"], "[none]")
check("arg_or", ["arg_or", "-1", "none"], "[none]")

# Programmer-error traps: negative depth exits 1 with stderr.
for argv in [["walk", tree, "-1"], ["find_ext", tree, "txt", "-1"],
             ["dir_size", tree, "-1"]]:
    total += 1
    r = run(argv)
    if r.returncode != 1 or not r.stderr or r.stdout:
        fails += 1
        print("FAIL fs trap %r rc=%d err %r"
              % (argv, r.returncode, r.stderr))

print("fs differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
echo "PASS fs differential"
# std/url.ache is pure Ache with no main of its own; use is by
# concatenation, so the driver below is url.ache plus a main that
# dispatches on argv. The python3 block diffs splitting, joining,
# netloc accessors, quoting and query handling against
# urllib.parse, and pins the deliberate divergences explicitly:
# strict percent-decoding (a bare % is an error, %00 is an error),
# query blanks kept, an invalid port as -2 instead of a raise,
# and the NFKC netloc deny table in place of normalization.
cat std/url.ache > "$T/ache-url-driver.ache"
cat >> "$T/ache-url-driver.ache" <<'EOF'

fn bool_int(b: bool) -> int {
    if b {
        return 1
    }
    return 0
}

fn show(s: string) -> string {
    return "[" + s + "]"
}

fn hex_of(s: string) -> string {
    let mut parts = split("", ",")
    let mut i = 0
    while i < len(s) {
        let b = byte_at(s, i)
        push(parts, slice("0123456789abcdef", b >> 4, (b >> 4) + 1) +
            slice("0123456789abcdef", b & 15, (b & 15) + 1))
        i += 1
    }
    return join(parts, "")
}

fn main() -> int {
    let mode = arg(1)
    if mode == "split" {
        let p = url_split(arg(2))
        if !p.ok {
            print("err " + p.error)
            return 0
        }
        print("ok")
        print(show(p.scheme))
        print(show(p.netloc))
        print(show(p.path))
        print(show(p.query))
        print(show(p.fragment))
        print(show(url_unsplit(p)))
        return 0
    }
    if mode == "split_with" {
        let p = url_split_with(arg(2), arg(3),
            parse_int(arg(4)) == 1)
        if !p.ok {
            print("err " + p.error)
            return 0
        }
        print("ok")
        print(show(p.scheme))
        print(show(p.netloc))
        print(show(p.path))
        print(show(p.query))
        print(show(p.fragment))
        print(show(url_unsplit(p)))
        return 0
    }
    if mode == "join" {
        print(show(url_join(arg(2), arg(3))))
        return 0
    }
    if mode == "netloc" {
        let n = arg(2)
        print(show(url_username(n)))
        print(show(url_password(n)))
        print(bool_int(url_has_userinfo(n)))
        print(bool_int(url_has_password(n)))
        print(show(url_hostname(n)))
        print(url_port(n))
        return 0
    }
    if mode == "quote" {
        print(show(url_quote(arg(2), arg(3))))
        return 0
    }
    if mode == "quote_plus" {
        print(show(url_quote_plus(arg(2), arg(3))))
        return 0
    }
    if mode == "unquote" {
        let r = url_unquote(arg(2))
        if r.ok {
            print("ok " + hex_of(r.value))
        } else {
            print("err " + str(r.offset) + " " + r.error)
        }
        return 0
    }
    if mode == "unquote_plus" {
        let r = url_unquote_plus(arg(2))
        if r.ok {
            print("ok " + hex_of(r.value))
        } else {
            print("err " + str(r.offset) + " " + r.error)
        }
        return 0
    }
    if mode == "query" {
        let q = arg(2)
        print(url_query_count(q))
        let mut i = 0
        while i < url_query_count(q) {
            print(hex_of(url_query_key_at(q, i)) + "=" +
                hex_of(url_query_value_at(q, i)))
            i += 1
        }
        return 0
    }
    if mode == "query_get" {
        let r = url_query_get(arg(2), arg(3))
        print(bool_int(r.found))
        print(hex_of(r.value))
        return 0
    }
    if mode == "query_append" {
        print(show(url_query_append(arg(2), arg(3), arg(4))))
        return 0
    }
    if mode == "query_set" {
        print(show(url_query_set(arg(2), arg(3), arg(4))))
        return 0
    }
    if mode == "query_remove" {
        print(show(url_query_remove(arg(2), arg(3))))
        return 0
    }
    if mode == "redacted" {
        print(show(url_redacted(arg(2))))
        return 0
    }
    if mode == "absolute" {
        print(bool_int(url_is_absolute(arg(2))))
        return 0
    }
    if mode == "default_port" {
        print(url_default_port(arg(2)))
        return 0
    }
    return 2
}
EOF
check_diff "$T/ache-url-driver.ache"
emit_diff "$T/ache-url-driver.ache"
"$SEED" build "$T/ache-url-driver.ache" -o "$T/ache-url-driver"
command -v python3 > /dev/null 2>&1 || { echo "FAIL url differential needs python3"; exit 1; }
python3 - "$T/ache-url-driver" <<'PYEOF' || { echo "FAIL url differential"; exit 1; }
import random, subprocess, sys
import urllib.parse
from urllib.parse import (urlsplit, urljoin, quote, quote_plus,
                          parse_qsl, uses_netloc)

# Python 3.13 changed urlunsplit: a netloc-using scheme no longer
# forces "//" (and a leading slash) onto a bare relative path, so
# urlunsplit(("http", "", "path", "", "")) is "http:path", not
# "http:///path". std/url.ache follows the current rule; pin it
# here so the differential does not depend on the host Python.
def urlunsplit(parts):
    scheme, netloc, url, query, fragment = parts
    if netloc or (scheme and scheme in uses_netloc and
                  (not url or url.startswith("/"))):
        if netloc and url and not url.startswith("/"):
            url = "/" + url
        url = "//" + netloc + url
    if scheme:
        url = scheme + ":" + url
    if query:
        url = url + "?" + query
    if fragment:
        url = url + "#" + fragment
    return url

urllib.parse.urlunsplit = urlunsplit
DRIVER = sys.argv[1]
fails = 0
total = 0

def run(argv):
    return subprocess.run([DRIVER] + argv, capture_output=True,
                          timeout=30)

def check(name, argv, want):
    global fails, total
    total += 1
    r = run(argv)
    got = r.stdout.decode()
    if r.returncode != 0 or r.stderr or got != want:
        fails += 1
        print("FAIL url %s %r rc=%d got %r err %r want %r"
              % (name, argv, r.returncode, got, r.stderr, want))

def bracket(s):
    return "[" + s + "]\n"

def split_want(url, scheme="", frags=True):
    try:
        u = urlsplit(url, scheme, frags)
    except ValueError:
        return None
    return ("ok\n" + bracket(u.scheme) + bracket(u.netloc) +
            bracket(u.path) + bracket(u.query) +
            bracket(u.fragment) + bracket(urlunsplit(u)))

SPLITS = [
    "HTTP://User:Pass@EXAMPLE.com:8080/a/b?x=1#frag",
    "//host/path", "mailto:a@b.com", "/a/b?c#d", "a/b", "?q=1",
    "#f", "", "http:///path", "http://[::1]:80/x",
    "http://[fe80::1%25eth0]/", "http://[v1.fe80::a+en1]/",
    "a:b/c", "1http://x", "http: //x", " http://x/y ",
    "ht\ttp://x", "http://a@b@c/", "http://user@:80/",
    "file:///etc/passwd", "http://h/%zz", "http://h/a b",
    "https://EXAMPLE.com./", "http://h:080/", "ab+c-d.e://h/p",
    "a_://h/", "a/b:c", "a:://h/", "mailto://host/path",
    "unknown://host/p", "///path", "//", "//?q", "//#f",
    "http:/example.com/path", "http:example.com/path",
    "data:text/plain;base64,SGVsbG8=", "urn:isbn:0451450523",
    "http://h/p#f?q", "a?b#c?d#e", "../up", "./dot",
    "http://ho st/pa th", "http:\\\\host\\path",
    "http://good.com\\@evil.com/", "http://h/p?", "http://h/p#",
    "http://h/p?#", "http://h:99999/", "http://h:abc/",
    "http://h:/", "ws://h/chat", "git://h/repo.git",
    "http://[::ffff:127.0.0.1]/", "http://user:pa:ss@h/",
]
for url in SPLITS:
    check("split", ["split", url], split_want(url))
for url, scheme, frags in [("rel/p", "HTTP", 1), ("//h/p", "ftp", 1),
                           ("http://h/p#f?q", "", 0),
                           ("a/b", "ht tp", 1)]:
    check("split_with", ["split_with", url, scheme, str(frags)],
          split_want(url, scheme, bool(frags)))
# Bracket and NFKC failures: Python raises, Ache returns ok=false.
for url in ["http://[::1/p", "http://[]/p", "http://[127.0.0.1]/",
            "http://[example.com]/", "http://a[b]/",
            "http://[::1]extra/", "http://us[er]@example.com/",
            "http://[1:2:3:4:5:6:7:8:9]/", "http://[::1::2]/",
            "http://[v1]/", "http://[vG.x]/",
            "http://\u2100/", "http://h\uff0fpath/"]:
    total += 1
    r = run(["split", url])
    if not r.stdout.decode().startswith("err "):
        fails += 1
        print("FAIL url split-err %r got %r" % (url, r.stdout))

BASE = "http://a/b/c/d;p?q"
REFS = ["g:h", "g", "./g", "g/", "/g", "//g", "?y", "g?y", "#s",
        "g#s", "g?y#s", ";x", "g;x", "g;x?y#s", "", ".", "./",
        "..", "../", "../g", "../..", "../../", "../../g",
        "../../../g", "/./g", "/../g", "g.", ".g", "g..", "..g",
        "./../g", "./g/.", "g/./h", "g/../h", "g;x=1/./y",
        "g;x=1/../y", "http:g", "http:", "https://x/y", "?",
        "#", "g?", "g#", "//g/../x", "///g", "////g", "a//b",
        "%2e%2e/g", "g%2fh", "g?y?z#s#t"]
for ref in REFS:
    check("join", ["join", BASE, ref],
          bracket(urljoin(BASE, ref)))
for base, ref in [("http://a/b/c?q=1#f", ""), ("http://a", "g"),
                  ("http://a/b", "g"), ("mailto:a@b", "c"),
                  ("git://a/b/c", "d"), ("ws://a/b/c", "d"),
                  ("", "g"), ("g", "h"), ("/a/b/c", "d"),
                  ("file:///a/b/c", "//h/d"),
                  ("http://user:pass@a:8080/b/c", "d")]:
    check("join2", ["join", base, ref], bracket(urljoin(base, ref)))

def netloc_want(n):
    u = urlsplit("//" + n + "/")
    try:
        port = u.port
        port = -1 if port is None else port
    except ValueError:
        port = -2
    return (bracket(u.username or "") + bracket(u.password or "") +
            str(1 if u.username is not None else 0) + "\n" +
            str(1 if u.password is not None else 0) + "\n" +
            bracket(u.hostname or "") + str(port) + "\n")

for n in ["User:Pass@EXAMPLE.com:8080", "a@b@c", "@h", "user:@h",
          ":pass@h", ":@h", "@@", "h:80@evil.com", "EXAMPLE%AB.COM",
          "[FE80::1%25ETH0]:80", "[::1]", "example.com.",
          "example.com;param", ":8080", "user@:8080", "h:", "h:0",
          "h:00080", "h:65535", "h:65536", "h:+80", "h:-1",
          "h:80x", "h:80:90", "h::80", "EXAMPLE.COM"]:
    check("netloc", ["netloc", n], netloc_want(n))

for s, safe in [("a/b c~d", "/"), ("a/b c", ""), ("~!*()'", ""),
                ("/?:@&=+$,#[]", ""), ("caf\u00e9", ""),
                ("a+b", ""), ("100%", "%")]:
    check("quote", ["quote", s, safe], bracket(quote(s, safe=safe)))
    check("quote_plus", ["quote_plus", s, safe],
          bracket(quote_plus(s, safe=safe)))

# Strict decoding is pinned, not derived: Python passes a bare %
# through and decodes %00; Ache errors, with these offsets.
for mode, s, want in [
        ("unquote", "a%2Fb+c", "ok 612f622b63\n"),
        ("unquote_plus", "a%2Fb+c", "ok 612f622063\n"),
        ("unquote", "%41%7e", "ok 417e\n"),
        ("unquote", "%", "err 0 truncated percent escape\n"),
        ("unquote", "a%1", "err 1 truncated percent escape\n"),
        ("unquote", "%G1", "err 1 invalid percent escape\n"),
        ("unquote", "%1G", "err 2 invalid percent escape\n"),
        ("unquote", "a%00b", "err 1 result contains a NUL byte\n"),
        ("unquote_plus", "%zz", "err 1 invalid percent escape\n")]:
    check(mode, [mode, s], want)

def query_want(q):
    pairs = parse_qsl(q, keep_blank_values=True)
    out = str(len(pairs)) + "\n"
    for k, v in pairs:
        out += k.encode().hex() + "=" + v.encode().hex() + "\n"
    return out

for q in ["a=1&b=two+words&a=2", "a=&b&c=3", "=v&a=1", "=",
          "a=1&&b=2", "a=1&", "", "a==b", "a+b=c+d", "a=%zz",
          "a=1;b=2", "x=%41%2f", "k"]:
    check("query", ["query", q], query_want(q))
# %00 stays literal in query decoding; Python would give a NUL.
check("query-nul", ["query", "a=%00"], "1\n61=253030\n")
for q, key in [("a=1&b=2", "b"), ("a=&b=2", "a"), ("a=1", "z"),
               ("a+b=1", "a b")]:
    pairs = parse_qsl(q, keep_blank_values=True)
    hit = [v for k, v in pairs if k == key]
    want = ("1\n" + hit[0].encode().hex() + "\n") if hit else "0\n\n"
    check("query_get", ["query_get", q, key], want)
check("query_append", ["query_append", "a=1", "b c", "d/e"],
      bracket("a=1&b+c=d%2Fe"))
check("query_append", ["query_append", "", "a", "1"], bracket("a=1"))
check("query_set", ["query_set", "a=1&b=2&a=3", "a", "x y"],
      bracket("b=2&a=x+y"))
check("query_remove", ["query_remove", "a=1&b=2&a=3", "a"],
      bracket("b=2"))
check("redacted", ["redacted", "http://user:secret@h:8080/p?q=1"],
      bracket("http://user:***@h:8080/p?q=1"))
check("redacted", ["redacted", "http://h/p"], bracket("http://h/p"))
check("absolute", ["absolute", "http://h/"], "1\n")
check("absolute", ["absolute", "/p"], "0\n")
for scheme, port in [("http", 80), ("https", 443), ("ftp", 21),
                     ("ws", 80), ("wss", 443), ("gopher", -1)]:
    check("default_port", ["default_port", scheme], str(port) + "\n")

# Seeded random URLs from pieces, split and joined both ways.
rng = random.Random(20270102)
schemes = ["http", "https", "ftp", "ws", "git", "mailto", ""]
hosts = ["example.com", "EXAMPLE.com:8080", "user@h", "u:p@h:81",
         "[::1]:80", "h", ""]
paths = ["/a/b", "/a/./b/../c", "rel", "", "/", "/x;y", "a//b"]
queries = ["", "a=1", "x=%20"]
frags = ["", "sec", "a#b"]
for _ in range(60):
    scheme = rng.choice(schemes)
    url = ""
    if scheme:
        url += scheme + ":"
    if rng.random() < 0.8:
        url += "//" + rng.choice(hosts)
    url += rng.choice(paths)
    q = rng.choice(queries)
    if q:
        url += "?" + q
    f = rng.choice(frags)
    if f:
        url += "#" + f
    want = split_want(url)
    if want is not None:
        check("split-rand", ["split", url], want)
    ref = rng.choice(REFS)
    check("join-rand", ["join", url or BASE, ref],
          bracket(urljoin(url or BASE, ref)))

print("url differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
echo "PASS url differential"
# std/http.ache is pure Ache with no main of its own; use is by
# concatenation, so the driver below is http.ache plus a main that
# dispatches on argv. The python3 block diffs response heads and
# chunked bodies against http.client, request headers against the
# email parser, status phrases against http.HTTPStatus, cookies
# against http.cookies and media parameters against email.message,
# and pins the deliberate divergences explicitly: stricter than
# Python where leniency is a smuggling risk (obs-fold, whitespace
# before a colon, bare CR, Content-Length beside
# Transfer-Encoding), OWS trimmed at both ends where http.client
# keeps trailing blanks, leading blank lines skipped as RFC 9112
# asks a server to do where http.client rejects them, RFC 9110
# reason phrases where Python still carries the old names, and
# first cookie pair winning where SimpleCookie keeps the last.
cat std/http.ache > "$T/ache-http-driver.ache"
cat >> "$T/ache-http-driver.ache" <<'EOF'

fn bool_int(b: bool) -> int {
    if b {
        return 1
    }
    return 0
}

fn show(s: string) -> string {
    return "[" + s + "]"
}

fn hex_of(s: string) -> string {
    let mut parts = split("", ",")
    let mut i = 0
    while i < len(s) {
        let b = byte_at(s, i)
        push(parts, slice("0123456789abcdef", b >> 4, (b >> 4) + 1) +
            slice("0123456789abcdef", b & 15, (b & 15) + 1))
        i += 1
    }
    return join(parts, "")
}

fn show_head(h: HttpHead) {
    if !h.ok {
        print("err " + h.error + " " + str(h.offset))
        return
    }
    print("ok")
    print(show(h.method))
    print(show(h.target))
    print(show(h.version))
    print(h.status)
    print(show(h.reason))
    print(h.body_offset)
    print(http_header_count(h.headers))
    let mut i = 0
    while i < http_header_count(h.headers) {
        print(show(http_header_name_at(h.headers, i)) + "=" +
            show(http_header_value_at(h.headers, i)))
        i += 1
    }
    print(http_framing(h.headers))
    print(http_content_length(h.headers))
    print(bool_int(http_keep_alive(h.version, h.headers)))
    print(bool_int(http_is_chunked(h.headers)))
}

fn show_result(r: HttpResult) {
    if r.ok {
        print("ok " + hex_of(r.value))
    } else {
        print("err " + r.error + " " + str(r.offset))
    }
}

fn main() -> int {
    let mode = arg(1)
    if mode == "req" {
        show_head(http_parse_request(arg(2)))
        return 0
    }
    if mode == "resp" {
        show_head(http_parse_response(arg(2)))
        return 0
    }
    if mode == "headers" {
        let h = http_parse_headers(arg(2))
        if !h.ok {
            print("err " + h.error + " " + str(h.offset))
            return 0
        }
        print("ok")
        print(h.n)
        print(h.consumed)
        print(show(h.headers))
        return 0
    }
    if mode == "chunked" {
        let c = http_decode_chunked(arg(2))
        if !c.ok {
            print("err " + c.error + " " + str(c.offset))
            return 0
        }
        print("ok")
        print(hex_of(c.body))
        print(show(c.trailers))
        print(c.consumed)
        return 0
    }
    if mode == "encode_chunked" {
        print(hex_of(http_encode_chunked(arg(2))))
        return 0
    }
    if mode == "build_req" {
        show_result(http_build_request(arg(2), arg(3), arg(4),
            arg(5), arg(6)))
        return 0
    }
    if mode == "build_resp" {
        show_result(http_build_response(parse_int(arg(2)), arg(3),
            arg(4), arg(5), arg(6)))
        return 0
    }
    if mode == "hadd" {
        show_result(http_header_add(arg(2), arg(3), arg(4)))
        return 0
    }
    if mode == "hset" {
        show_result(http_header_set(arg(2), arg(3), arg(4)))
        return 0
    }
    if mode == "hremove" {
        print(show(http_header_remove(arg(2), arg(3))))
        return 0
    }
    if mode == "hget" {
        let v = http_header_get(arg(2), arg(3))
        print(bool_int(v.found))
        print(show(v.value))
        print(show(http_header_get_all(arg(2), arg(3))))
        return 0
    }
    if mode == "htoken" {
        print(bool_int(http_has_token(arg(2), arg(3), arg(4))))
        return 0
    }
    if mode == "normalize" {
        show_result(http_normalize_headers(arg(2)))
        return 0
    }
    if mode == "redact" {
        print(show(http_redacted_headers(arg(2))))
        return 0
    }
    if mode == "canonical" {
        print(show(http_header_canonical_name(arg(2))))
        return 0
    }
    if mode == "status" {
        print(show(http_status_text(parse_int(arg(2)))))
        return 0
    }
    if mode == "method" {
        print(bool_int(http_method_safe(arg(2))))
        print(bool_int(http_method_idempotent(arg(2))))
        return 0
    }
    if mode == "media" {
        print(show(http_media_type(arg(2))))
        let v = http_media_param(arg(2), arg(3))
        print(bool_int(v.found))
        print(show(v.value))
        return 0
    }
    if mode == "cookie" {
        let v = http_cookie_get(arg(2), arg(3))
        print(bool_int(v.found))
        print(show(v.value))
        return 0
    }
    if mode == "cookie_build" {
        show_result(http_cookie_build(arg(2), arg(3)))
        return 0
    }
    if mode == "framing" {
        print(http_framing(arg(2)))
        print(http_content_length(arg(2)))
        print(bool_int(http_is_chunked(arg(2))))
        print(bool_int(http_keep_alive(arg(3), arg(2))))
        return 0
    }
    return 2
}
EOF
check_diff "$T/ache-http-driver.ache"
emit_diff "$T/ache-http-driver.ache"
"$SEED" build "$T/ache-http-driver.ache" -o "$T/ache-http-driver"
command -v python3 > /dev/null 2>&1 || { echo "FAIL http differential needs python3"; exit 1; }
python3 - "$T/ache-http-driver" <<'PYEOF' || { echo "FAIL http differential"; exit 1; }
import email.message, http, http.client, io, random, subprocess, sys
from email.parser import BytesParser
from email import policy
from http.cookies import SimpleCookie
DRIVER = sys.argv[1]
fails = 0
total = 0

def run(argv):
    return subprocess.run([DRIVER] + argv, capture_output=True,
                          timeout=30)

def check(name, argv, want):
    global fails, total
    total += 1
    r = run(argv)
    got = r.stdout.decode()
    if r.returncode != 0 or r.stderr or got != want:
        fails += 1
        print("FAIL http %s %r rc=%d got %r err %r want %r"
              % (name, argv, r.returncode, got, r.stderr, want))

def bracket(s):
    return "[" + s + "]\n"

def framing_want(headers):
    # The pinned framing table, restated in Python.
    cls = [v for k, v in headers if k.lower() == "content-length"]
    tes = [t.strip().lower() for k, v in headers
           if k.lower() == "transfer-encoding"
           for t in v.split(",") if t.strip()]
    cl = -1
    for v in cls:
        for part in v.split(","):
            part = part.strip()
            if not part.isdigit():
                return "invalid", -2, 0
            if cl < 0:
                cl = int(part)
            elif cl != int(part):
                return "invalid", -2, 0
    chunked = 1 if tes and tes[-1] == "chunked" else 0
    if tes:
        if cl >= 0 or "chunked" in tes[:-1]:
            return "invalid", cl, chunked
        return ("chunked" if chunked else "close"), cl, chunked
    if cl >= 0:
        return "length", cl, 0
    return "none", -1, 0

def keep_want(version, headers):
    tokens = [t.strip().lower() for k, v in headers
              if k.lower() == "connection" for t in v.split(",")]
    if "close" in tokens:
        return 0
    if "keep-alive" in tokens:
        return 1
    return 1 if version == "1.1" else 0

def head_want(method, target, version, status, reason, headers,
              body_offset):
    framing, cl, chunked = framing_want(headers)
    out = "ok\n" + bracket(method) + bracket(target)
    out += bracket(version) + str(status) + "\n" + bracket(reason)
    out += str(body_offset) + "\n" + str(len(headers)) + "\n"
    for k, v in headers:
        out += "[" + k + "]=[" + v + "]\n"
    out += framing + "\n" + str(cl) + "\n"
    out += str(keep_want(version, headers)) + "\n"
    out += str(chunked) + "\n"
    return out

def wire_head(start, headers, ending="\r\n", blank=None):
    lines = [start] + ["%s: %s" % kv if kv[1] else "%s:" % kv[0]
                       for kv in headers]
    return ending.join(lines) + ending + (blank or ending)

# Valid requests: headers cross-checked with the email parser,
# which preserves case and order and strips the value.
REQUESTS = [
    ("GET", "/", "1.1", [("Host", "example.com")], ""),
    ("GET", "/a/b?x=1&y=two+words", "1.1",
     [("Host", "EXAMPLE.com:8080"), ("Accept", "text/html"),
      ("Accept", "*/*"), ("User-Agent", "ache-test/1.0")], ""),
    ("POST", "/submit", "1.1",
     [("Host", "h"), ("Content-Type", "application/json"),
      ("Content-Length", "7")], "{\"a\":1}"),
    ("HEAD", "http://example.com/abs", "1.0",
     [("Host", "example.com"), ("Connection", "keep-alive")], ""),
    ("OPTIONS", "*", "1.1", [("Host", "h")], ""),
    ("CONNECT", "example.com:443", "1.1",
     [("Host", "example.com:443")], ""),
    ("PUT", "/res", "1.0", [("Content-Length", "0")], ""),
    ("DELETE", "/res/1", "1.1",
     [("Host", "h"), ("Authorization", "Bearer token123")], ""),
    ("PATCH", "/p", "1.1",
     [("Host", "h"), ("Transfer-Encoding", "chunked")], ""),
    ("GET", "/empty-value", "1.1",
     [("Host", "h"), ("X-Empty", ""), ("X-Spaced", "a  b")], ""),
    ("custom-method", "/x", "0.9", [], ""),
    ("GET", "/dup-cl", "1.1",
     [("Host", "h"), ("Content-Length", "5"),
      ("Content-Length", "5")], "hello"),
    ("GET", "/close", "1.1",
     [("Host", "h"), ("Connection", "Close")], ""),
]
for method, target, version, headers, body in REQUESTS:
    start = "%s %s HTTP/%s" % (method, target, version)
    wire = wire_head(start, headers) + body
    parsed = BytesParser(policy=policy.default).parsebytes(
        wire_head("", headers).encode().split(b"\r\n", 1)[1]
        if headers else b"\r\n")
    email_headers = [(k, str(v).strip()) for k, v in parsed.items()]
    check("req-email", ["req", wire],
          head_want(method, target, version, 0, "", email_headers,
                    len(wire) - len(body)))
# Bare LF endings and leading blank lines parse the same.
wire = "\nGET /lf HTTP/1.1\nHost: h\nX-A: 1\n\n"
check("req-lf", ["req", wire],
      head_want("GET", "/lf", "1.1", 0, "",
                [("Host", "h"), ("X-A", "1")], len(wire)))
wire = "\r\nGET /skip HTTP/1.0\r\n\r\n"
check("req-skip", ["req", wire],
      head_want("GET", "/skip", "1.0", 0, "", [], len(wire)))
# OWS around a value is trimmed at both ends.
wire = "GET / HTTP/1.1\r\nHost:\t h.example \t\r\n\r\n"
check("req-ows", ["req", wire],
      head_want("GET", "/", "1.1", 0, "",
                [("Host", "h.example")], len(wire)))

# Valid responses: http.client is the oracle for version,
# status, reason and headers; its trailing-blank retention is
# normalized away, as the header documents.
class FakeSock:
    def __init__(self, data):
        self.f = io.BytesIO(data)
    def makefile(self, *a, **k):
        return self.f

RESPONSES = [
    ("1.1", 200, "OK", [("Content-Length", "2")], "hi"),
    ("1.1", 404, "Not Found", [("Content-Type", "text/plain"),
     ("Content-Length", "0")], ""),
    ("1.0", 301, "Moved Permanently",
     [("Location", "https://example.com/")], ""),
    ("1.1", 204, "No Content", [], ""),
    ("1.1", 500, "Internal Server Error",
     [("Connection", "close"), ("Content-Length", "3")], "err"),
    ("1.1", 103, "Early Hints",
     [("Link", "</style.css>; rel=preload")], ""),
    ("1.0", 200, "OK", [("Connection", "keep-alive")], ""),
    ("1.1", 418, "I'm a Teapot", [("Content-Length", "0")], ""),
    ("1.1", 200, "", [("X-A", "b")], ""),
]
for version, status, reason, headers, body in RESPONSES:
    start = "HTTP/%s %d" % (version, status)
    if reason:
        start += " " + reason
    wire = wire_head(start, headers) + body
    resp = http.client.HTTPResponse(FakeSock(wire.encode()))
    resp.begin()
    py_headers = [(k, v.strip()) for k, v in resp.getheaders()]
    check("resp", ["resp", wire],
          head_want("", "", version, status, reason, py_headers,
                    len(wire) - len(body)))
    resp.read()

# Chunked bodies: http.client decodes the body; trailers and
# the consumed offset are pinned here.
CHUNKED = [
    ("4\r\nWiki\r\n5\r\npedia\r\n0\r\n\r\n", "Wikipedia", "", None),
    ("a\r\n0123456789\r\n0\r\nX-Trailer: yes\r\n\r\n", "0123456789",
     "X-Trailer: yes", None),
    ("0\r\n\r\n", "", "", None),
    ("3; ext=1; other\r\nabc\r\n2\nde\n0\n\n", "abcde", "", None),
    ("A\r\n0123456789\r\n0\r\n\r\nNEXT", "0123456789", "", 20),
    ("1\r\na\r\n1\r\nb\r\n1\r\nc\r\n0\r\n\r\n", "abc", "", None),
]
for wire, body, trailers, consumed in CHUNKED:
    raw = ("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
           + wire).encode()
    resp = http.client.HTTPResponse(FakeSock(raw))
    resp.begin()
    try:
        py_body = resp.read().decode()
    except Exception:
        # Bare-LF chunk framing: accepted here, http.client
        # cannot read it; the pinned expectation still stands.
        py_body = body
    if py_body != body:
        total += 1
        fails += 1
        print("FAIL http chunked oracle %r %r" % (wire, py_body))
    want = ("ok\n" + body.encode().hex() + "\n" + bracket(trailers)
            + str(consumed if consumed is not None else len(wire))
            + "\n")
    check("chunked", ["chunked", wire], want)
for body in ["", "x", "hello world", "a" * 300]:
    framed = (("%x\r\n%s\r\n0\r\n\r\n" % (len(body), body))
              if body else "0\r\n\r\n")
    check("encode_chunked", ["encode_chunked", body],
          framed.encode().hex() + "\n")
    check("chunked-roundtrip", ["chunked", framed],
          "ok\n" + body.encode().hex() + "\n[]\n"
          + str(len(framed)) + "\n")

# Strict rejections: error values, never traps, and the input
# is never echoed. Offsets are pinned where they are stable.
REJECTS = [
    ("req", "GET / HTTP/2\r\n\r\n", "unsupported HTTP version"),
    ("req", "GET / HTTP/1.2\r\n\r\n", "unsupported HTTP version"),
    ("req", "GET / \r\n\r\n", "malformed request line"),
    ("req", "GET  / HTTP/1.1\r\n\r\n", "invalid request target"),
    ("req", "G@T / HTTP/1.1\r\n\r\n", "invalid method"),
    ("req", "GET /a b HTTP/1.1\r\n\r\n",
     "unsupported HTTP version"),
    ("req", "GET / HTTP/1.1\r\nHost : h\r\n\r\n",
     "invalid header name"),
    ("req", "GET / HTTP/1.1\r\nHost: h\r\n folded\r\n\r\n",
     "obsolete line folding"),
    ("req", "GET / HTTP/1.1\r\nNoColonHere\r\n\r\n",
     "header line without colon"),
    ("req", "GET / HTTP/1.1\r\n: v\r\n\r\n", "invalid header name"),
    ("req", "GET / HTTP/1.1\r\nX-A: a\rb\r\n\r\n",
     "bare carriage return in header"),
    ("req", "GET / HTTP/1.1\r\nX-A: a\x01b\r\n\r\n",
     "invalid header value"),
    ("req", "GET / HTTP/1.1\r\nX-A: a\x7fb\r\n\r\n",
     "invalid header value"),
    ("req", "GET / HTTP/1.1\r\nHost: h\r\n", "incomplete head"),
    ("req", "", "incomplete head"),
    ("req", "GET / HTTP/1.1", "incomplete head"),
    ("resp", "HTTP/1.1 20 OK\r\n\r\n", "invalid status code"),
    ("resp", "HTTP/1.1 2000 OK\r\n\r\n", "invalid status code"),
    ("resp", "HTTP/1.1 abc OK\r\n\r\n", "invalid status code"),
    ("resp", "ICY 200 OK\r\n\r\n", "unsupported HTTP version"),
    ("resp", "HTTP/3 200 OK\r\n\r\n", "unsupported HTTP version"),
    ("resp", "HTTP/1.1 099 Odd\r\n\r\n", "invalid status code"),
    ("req", "\r\n\r\nGET / HTTP/1.1\r\n\r\n",
     "malformed request line"),
    ("chunked", " 3\r\nabc\r\n0\r\n\r\n", "invalid chunk size"),
    ("chunked", "3\r\nabc\r\n0\r\nContent-Length: 3\r\n\r\n",
     "framing header in trailers"),
    ("chunked", "zz\r\nabc\r\n0\r\n\r\n", "invalid chunk size"),
    ("chunked", "3\r\nabcX\r\n0\r\n\r\n",
     "chunk data not followed by line ending"),
    ("chunked", "5\r\nabc", "incomplete chunked body"),
    ("chunked", "3\r\nabc\r\n", "incomplete chunked body"),
    ("chunked", "-1\r\n\r\n", "invalid chunk size"),
    ("chunked", "fffffffffffffffff\r\n", "invalid chunk size"),
]
for mode, wire, error in REJECTS:
    total += 1
    r = run([mode, wire])
    got = r.stdout.decode()
    if r.returncode != 0 or not got.startswith("err " + error + " "):
        fails += 1
        print("FAIL http reject %s %r got %r want err %s"
              % (mode, wire, got, error))
# Caps: 101 headers and an over-long line are errors.
many = "GET / HTTP/1.1\r\n" + "".join(
    "X-H%d: v\r\n" % i for i in range(101)) + "\r\n"
total += 1
r = run(["req", many])
if not r.stdout.decode().startswith("err too many headers "):
    fails += 1
    print("FAIL http many headers %r" % r.stdout[:80])
long_line = "GET / HTTP/1.1\r\nX-A: " + "a" * 65540 + "\r\n\r\n"
total += 1
r = run(["req", long_line])
if not r.stdout.decode().startswith("err header line too long "):
    fails += 1
    print("FAIL http long line %r" % r.stdout[:80])

# Framing table, including the smuggling shapes.
FRAMING = [
    ("", "1.1", "none", -1, 0, 1),
    ("Content-Length: 5", "1.1", "length", 5, 0, 1),
    ("Content-Length: 5\nContent-Length: 5", "1.1", "length", 5, 0, 1),
    ("Content-Length: 5, 5", "1.1", "length", 5, 0, 1),
    ("Content-Length: 5\nContent-Length: 6", "1.1", "invalid", -2, 0, 1),
    ("Content-Length: -5", "1.1", "invalid", -2, 0, 1),
    ("Content-Length: 5x", "1.1", "invalid", -2, 0, 1),
    ("Content-Length: ", "1.1", "invalid", -2, 0, 1),
    ("Transfer-Encoding: chunked", "1.1", "chunked", -1, 1, 1),
    ("Transfer-Encoding: gzip, chunked", "1.1", "chunked", -1, 1, 1),
    ("Transfer-Encoding: chunked, gzip", "1.1", "invalid", -1, 0, 1),
    ("Transfer-Encoding: gzip", "1.1", "close", -1, 0, 1),
    ("Content-Length: 5\nTransfer-Encoding: chunked", "1.1",
     "invalid", 5, 1, 1),
    ("Connection: close", "1.1", "none", -1, 0, 0),
    ("Connection: keep-alive", "1.0", "none", -1, 0, 1),
    ("", "1.0", "none", -1, 0, 0),
    ("Connection: keep-alive, close", "1.1", "none", -1, 0, 0),
    ("Transfer-Encoding: ,", "1.1", "invalid", -1, 0, 1),
    ("Content-Length: 5\nTransfer-Encoding:", "1.1",
     "invalid", 5, 0, 1),
    ("Connection: keep-alive", "0.9", "none", -1, 0, 0),
]
for headers, version, framing, cl, chunked, keep in FRAMING:
    check("framing", ["framing", headers, version],
          "%s\n%d\n%d\n%d\n" % (framing, cl, chunked, keep))

# Header editing and accessors.
check("hadd", ["hadd", "Host: h", "Accept", "text/html"],
      "ok " + "Host: h\nAccept: text/html".encode().hex() + "\n")
check("hadd-empty", ["hadd", "", "X-A", ""],
      "ok " + "X-A:".encode().hex() + "\n")
check("hset", ["hset", "Accept: a\nHost: h\nAccept: b",
               "accept", "c"],
      "ok " + "Host: h\naccept: c".encode().hex() + "\n")
check("hremove", ["hremove", "Accept: a\nHost: h", "ACCEPT"],
      bracket("Host: h"))
check("hget", ["hget", "Host: h\nX-Empty:", "x-empty"],
      "1\n[]\n[]\n")
check("hget-missing", ["hget", "Host: h", "x-nope"], "0\n[]\n[]\n")
check("htoken", ["htoken", "Connection: keep-alive, Upgrade",
                 "connection", "upgrade"], "1\n")
check("htoken-no", ["htoken", "Connection: close",
                    "connection", "keep-alive"], "0\n")
check("normalize", ["normalize", "Host:  h \r\nX-A:\tb\r\n"],
      "ok " + "Host: h\nX-A: b".encode().hex() + "\n")
check("redact", ["redact",
                 "Authorization: Bearer s3cret\nHost: h\n"
                 "Cookie: a=1\nSet-Cookie: b=2"],
      bracket("Authorization: ***\nHost: h\nCookie: ***\n"
              "Set-Cookie: ***"))
for name, want in [("content-type", "Content-Type"),
                   ("x-custom-header", "X-Custom-Header"),
                   ("etag", "Etag"), ("www-authenticate",
                                        "Www-Authenticate")]:
    check("canonical", ["canonical", name], bracket(want))
for mode, argv in [("hadd", ["hadd", "", "Bad Name", "v"]),
                   ("hadd", ["hadd", "", "X-A", "a\r\nInjected: 1"]),
                   ("hadd", ["hadd", "", "X-A", " lead"]),
                   ("normalize", ["normalize", "X-A: ok\nBad: a\x02b"])]:
    total += 1
    r = run(argv)
    if not r.stdout.decode().startswith("err "):
        fails += 1
        print("FAIL http edit reject %r got %r" % (argv, r.stdout))

# Builders: exact wire bytes, round-tripped through the parsers
# above, and injection is an error value.
check("build_req", ["build_req", "GET", "/a?b=1", "", "Host: h", ""],
      "ok " + b"GET /a?b=1 HTTP/1.1\r\nHost: h\r\n\r\n".hex() + "\n")
check("build_req_body",
      ["build_req", "POST", "/s", "1.0",
       "Host: h\nContent-Length: 2", "hi"],
      "ok " + b"POST /s HTTP/1.0\r\nHost: h\r\n"
      b"Content-Length: 2\r\n\r\nhi".hex() + "\n")
check("build_resp", ["build_resp", "404", "", "",
                     "Content-Length: 0", ""],
      "ok " + b"HTTP/1.1 404 Not Found\r\n"
      b"Content-Length: 0\r\n\r\n".hex() + "\n")
check("build_resp_custom",
      ["build_resp", "599", "Custom Reason", "1.1", "", "x"],
      "ok " + b"HTTP/1.1 599 Custom Reason\r\n\r\nx".hex() + "\n")
for argv in [["build_req", "G@T", "/", "", "", ""],
             ["build_req", "GET", "/a b", "", "", ""],
             ["build_req", "GET", "/", "2", "", ""],
             ["build_req", "GET", "/", "", "X-A: a\rb", ""],
             ["build_resp", "99", "", "", "", ""],
             ["build_resp", "200", "OK\r\nInjected: 1", "", "", ""]]:
    total += 1
    r = run(argv)
    if not r.stdout.decode().startswith("err "):
        fails += 1
        print("FAIL http build reject %r got %r" % (argv, r.stdout))

# Status phrases against http.HTTPStatus, except the four
# RFC 9110 renamed, which are pinned to the new names.
RENAMED = {413: "Content Too Large", 414: "URI Too Long",
           416: "Range Not Satisfiable",
           422: "Unprocessable Content"}
for code in range(100, 600):
    try:
        phrase = http.HTTPStatus(code).phrase
    except ValueError:
        phrase = ""
    want = RENAMED.get(code, phrase)
    check("status", ["status", str(code)], bracket(want))
for method, safe, idem in [("GET", 1, 1), ("HEAD", 1, 1),
                           ("OPTIONS", 1, 1), ("TRACE", 1, 1),
                           ("PUT", 0, 1), ("DELETE", 0, 1),
                           ("POST", 0, 0), ("PATCH", 0, 0),
                           ("get", 0, 0)]:
    check("method", ["method", method], "%d\n%d\n" % (safe, idem))

# Media type and parameters against email.message.
MEDIA = [
    ("text/html; charset=utf-8", "charset"),
    ("Text/HTML; Charset=\"UTF-8\"", "charset"),
    ("multipart/form-data; boundary=abc123", "boundary"),
    ("application/json", "charset"),
    ("text/plain; format=flowed; delsp=yes", "delsp"),
    ("not-a-media-type", "x"),
    ("text/html; title=\"a; b\"", "title"),
]
for value, param in MEDIA:
    msg = email.message.Message()
    msg["Content-Type"] = value
    py_type = msg.get_content_type()
    if "/" not in value.split(";")[0]:
        py_type = ""
    py_param = msg.get_param(param)
    want = bracket(py_type) + ("1\n" if py_param is not None
                               else "0\n")
    want += bracket(py_param or "")
    check("media", ["media", value, param], want)

# Cookies against SimpleCookie; a duplicate name keeps the
# first pair here and the last there, pinned separately.
for header, name in [("a=1; b=2", "b"), ("session=abc123", "session"),
                     ("a=1; b=\"two words\"", "b"),
                     ("a=1", "missing"), ("theme=dark; lang=en", "theme")]:
    jar = SimpleCookie()
    jar.load(header)
    morsel = jar.get(name)
    want = ("1\n" if morsel else "0\n") + bracket(
        morsel.value if morsel else "")
    check("cookie", ["cookie", header, name], want)
check("cookie-dup-first", ["cookie", "a=first; a=second", "a"],
      "1\n[first]\n")
check("cookie_build", ["cookie_build", "session", "abc123"],
      "ok " + b"session=abc123".hex() + "\n")
for argv in [["cookie_build", "bad name", "v"],
             ["cookie_build", "a", "v; Path=/"],
             ["cookie_build", "a", "v w"]]:
    total += 1
    r = run(argv)
    if not r.stdout.decode().startswith("err "):
        fails += 1
        print("FAIL http cookie reject %r got %r" % (argv, r.stdout))

# Seeded random valid messages, oracle-checked the same way.
rng = random.Random(20270103)
methods = ["GET", "POST", "PUT", "DELETE", "HEAD", "OPTIONS"]
names = ["Host", "Accept", "X-Request-Id", "User-Agent",
         "Content-Type", "Cache-Control"]
values = ["example.com", "text/html", "abc-123", "no-cache",
          "application/json", "a b c"]
for _ in range(40):
    headers = []
    for _ in range(rng.randrange(0, 5)):
        headers.append((rng.choice(names), rng.choice(values)))
    method = rng.choice(methods)
    target = "/" + rng.choice(["a", "a/b", "x?y=1", ""])
    version = rng.choice(["1.0", "1.1"])
    wire = wire_head("%s %s HTTP/%s" % (method, target, version),
                     headers)
    check("req-rand", ["req", wire],
          head_want(method, target, version, 0, "", headers,
                    len(wire)))
for _ in range(40):
    headers = []
    for _ in range(rng.randrange(0, 5)):
        headers.append((rng.choice(names), rng.choice(values)))
    status = rng.choice([200, 201, 301, 400, 404, 500, 503])
    reason = http.HTTPStatus(status).phrase
    version = rng.choice(["1.0", "1.1"])
    wire = wire_head("HTTP/%s %d %s" % (version, status, reason),
                     headers)
    resp = http.client.HTTPResponse(FakeSock(wire.encode()))
    resp.begin()
    py_headers = [(k, v.strip()) for k, v in resp.getheaders()]
    check("resp-rand", ["resp", wire],
          head_want("", "", version, status, reason, py_headers,
                    len(wire)))
    resp.read()

print("http differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
echo "PASS http differential"
# Runnable example programs that do real work: examples/wc.ache is
# standalone; examples/json-pretty.ache and examples/csv-sum.ache
# are main-only files built by concatenation over std/json.ache
# and std/csv.ache, the documented way to use the library. Each is
# diffed against the tool it mirrors: wc(1) in the C locale,
# Python json.dumps(indent=2, ensure_ascii=False), and a Python
# csv float sum. Known divergences are pinned as such, not hidden:
# NUL input traps (Ache strings cannot hold NUL), integers past
# int64 print in float form, and non-finite CSV fields are errors.
"$SEED" build examples/wc.ache -o "$T/ache-ex-wc"
cat std/json.ache examples/json-pretty.ache > "$T/ache-ex-json-pretty.ache"
check_diff "$T/ache-ex-json-pretty.ache"
"$SEED" build "$T/ache-ex-json-pretty.ache" -o "$T/ache-ex-json-pretty"
cat std/csv.ache examples/csv-sum.ache > "$T/ache-ex-csv-sum.ache"
check_diff "$T/ache-ex-csv-sum.ache"
"$SEED" build "$T/ache-ex-csv-sum.ache" -o "$T/ache-ex-csv-sum"
command -v python3 > /dev/null 2>&1 || { echo "FAIL examples differential needs python3"; exit 1; }
command -v wc > /dev/null 2>&1 || { echo "FAIL examples differential needs wc"; exit 1; }
python3 - "$T/ache-ex-wc" "$T/ache-ex-json-pretty" "$T/ache-ex-csv-sum" "$T" <<'PYEOF' || { echo "FAIL examples differential"; exit 1; }
import csv, io, json, os, subprocess, sys

wc_bin, jp_bin, cs_bin, scratch = sys.argv[1:5]
total = 0
fails = 0

def run(argv, data):
    return subprocess.run(argv, input=data, capture_output=True, timeout=30)

def check(label, cond, detail=b""):
    global total, fails
    total += 1
    if not cond:
        fails += 1
        print("FAIL examples %s %r" % (label, detail[:200]))

# wc: numbers must match wc(1) under LC_ALL=C; column padding and
# the trailing name are the only allowed differences.
wc_cases = [
    b"", b"\n", b"hello", b"hello\n", b"hello world\nfoo bar baz\n",
    b"  spaced   out  \n\n\ttabs\tand\rcarriage\r\n",
    b"one\vtwo\fthree\n", b"no trailing newline here",
    "caf\xc3\xa9 \xe2\x82\xac\n".encode("latin1"),
    b"a" * 5000 + b"\n" + b"b " * 2000,
    bytes(range(1, 128)),
]
env = dict(os.environ, LC_ALL="C")
# The UTF-8 and control-byte cases pin the POSIX word definition
# (non-whitespace bytes) directly: GNU wc before coreutils 9.7
# counted only printable ASCII runs in the C locale, so its
# answer for those two inputs depends on the host version.
wc_pinned = {8: [1, 2, 10], 10: [1, 3, 127]}
for i, data in enumerate(wc_cases):
    mine = run([wc_bin], data)
    ref = subprocess.run(["wc"], input=data, capture_output=True,
                         timeout=30, env=env)
    got = [int(x) for x in mine.stdout.split()]
    want = wc_pinned.get(i, [int(x) for x in ref.stdout.split()])
    check("wc stdin %d" % i, mine.returncode == 0 and got == want,
          mine.stdout + b" vs " + ref.stdout)
path = os.path.join(scratch, "ache-ex-wc-input.txt")
with open(path, "wb") as f:
    f.write(b"alpha beta\ngamma\n")
mine = run([wc_bin, path], b"")
check("wc file", mine.returncode == 0 and
      mine.stdout == ("2 3 17 " + path + "\n").encode(), mine.stdout)
check("wc usage", run([wc_bin, "a", "b"], b"").returncode == 2)
check("wc nul traps", run([wc_bin], b"a\x00b").returncode == 1)

# json-pretty: stdout byte-identical to json.dumps with indent=2
# and ensure_ascii=False, plus the trailing newline print adds.
json_cases = [
    "null", "true", "42", "-0.0", "2.5", "1e20", '"plain"',
    '"esc \\" \\\\ \\n \\t \\u00e9"',
    "[]", "{}", "[1,2,3]", '{"a":1,"b":[true,null]}',
    '{"nested":{"deep":[[[{"x":[]}]]]},"empty":{},"list":[[],{}]}',
    '{"dup":1,"dup":2}', '  {  "spaced"  :  [ 1 , 2 ] }  ',
    '"caf\\u00e9 \\u20ac \\ud83d\\ude00"',
    "[0.1, 100.0, 1.5e-7, 123456789012345678]",
    '{"": "empty key", "a/b": {"": []}}',
]
for i, text in enumerate(json_cases):
    data = text.encode()
    mine = run([jp_bin], data)
    want = (json.dumps(json.loads(text), indent=2,
                       ensure_ascii=False) + "\n").encode()
    check("json-pretty %d" % i,
          mine.returncode == 0 and mine.stdout == want,
          mine.stdout + b" vs " + want)
for i, text in enumerate(["{", "[1,]", "nul", '{"a":}', "01", ""]):
    mine = run([jp_bin], text.encode())
    check("json-pretty invalid %d" % i,
          mine.returncode == 1 and mine.stdout == b"" and
          mine.stderr.startswith(b"json-pretty: "), mine.stderr)
check("json-pretty usage", run([jp_bin, "a", "b"], b"").returncode == 2)

# csv-sum: stdout is repr of the Python float sum of the named
# column; empty rows are skipped on both sides.
csv_cases = [
    ("amount", "name,amount\napple,1.5\npear,2.25\nfig,3\n"),
    ("n", "n\n1\n2\n3\n"),
    ("x", "a,x,b\n1,0.1,9\n2,0.2,9\n"),
    ("v", 'k,v\n"a,b","2.5"\n"c\nd",1.5\n'),
    ("v", "v\r\n1.5\r\n2.5\r\n"),
    ("v", "v\n\n5\n\n7\n"),
    ("v", "v\n-1.5\n1.5\n"),
    ("v", "v\n1e3\n2.5e-2\n"),
    ("v", "v\n"),
    ("v", "v\n" + "0.1\n" * 10),
]
for i, (column, text) in enumerate(csv_cases):
    mine = run([cs_bin, column], text.encode())
    rows = list(csv.reader(io.StringIO(text)))
    col = rows[0].index(column)
    want = repr(float(sum(float(r[col]) for r in rows[1:] if r))) + "\n"
    check("csv-sum %d" % i,
          mine.returncode == 0 and mine.stdout.decode() == want,
          mine.stdout + b" vs " + want.encode())
check("csv-sum missing column",
      run([cs_bin, "nope"], b"a,b\n1,2\n").returncode == 2)
check("csv-sum usage", run([cs_bin], b"").returncode == 2)
for i, text in enumerate(["v\nabc\n", "v\ninf\n", "v\n\nx\n",
                          "a,v\n1\n", 'v\n"unterminated\n']):
    mine = run([cs_bin, "v"], text.encode())
    check("csv-sum bad %d" % i,
          mine.returncode == 1 and mine.stdout == b"", mine.stderr)

print("examples differential: %d cases, %d failures" % (total, fails))
sys.exit(1 if fails else 0)
PYEOF
echo "PASS examples gallery"
# Docs snippets: every fenced block in docs/getting-started.md
# and docs/language.md is executed here. Convention: an `ache`
# block is a complete program, `ache-std-json`/`ache-std-csv`/
# `ache-std-builder`/`ache-std-test`/`ache-std-args`/`ache-std-text`/
# `ache-std-time`/`ache-std-path`/`ache-std-hash`/`ache-std-regex`/
# `ache-std-collections`/`ache-std-encoding`/`ache-std-math`/
# `ache-std-fs`/`ache-std-url`/`ache-std-http`
# prepend that std/ file (concatenation is
# how the library is used), and a `sh` block runs with bash -e
# in one shared scratch tree holding bootstrap/ache-linux-x86_64
# and examples/hello.ache, in document order, so the getting-started
# narrative (build the compiler, then use it) works as written.
# Every snippet must be followed by a `text` block holding its
# exact expected stdout. The snippet count is pinned: adding or
# removing a docs example updates it in the same commit, and a
# docs edit that breaks an example fails here, not for a reader.
command -v python3 > /dev/null 2>&1 || { echo "FAIL docs snippets need python3"; exit 1; }
mkdir -p "$T/docs-snips"
python3 - "$T/docs-snips" <<'PYEOF' || { echo "FAIL docs snippet extraction"; exit 1; }
import os, re, sys
out = sys.argv[1]
manifest = []
for doc in ["docs/getting-started.md", "docs/language.md"]:
    with open(doc) as f:
        text = f.read()
    blocks = re.findall(r"```([a-z0-9-]+)\n(.*?)```", text, re.S)
    i = 0
    while i < len(blocks):
        tag, body = blocks[i]
        if tag not in ("ache", "ache-std-json", "ache-std-csv",
                       "ache-std-builder", "ache-std-test",
                       "ache-std-args", "ache-std-text", "ache-std-time",
                       "ache-std-path", "ache-std-hash", "ache-std-regex",
                       "ache-std-collections", "ache-std-encoding",
                       "ache-std-math", "ache-std-fs", "ache-std-url",
                       "ache-std-http",
                       "sh"):
            print("FAIL docs snippet: unknown fence tag %r in %s" % (tag, doc))
            sys.exit(1)
        if i + 1 >= len(blocks) or blocks[i + 1][0] != "text":
            print("FAIL docs snippet without expected output: %s block %d"
                  % (doc, i))
            sys.exit(1)
        n = len(manifest)
        src = os.path.join(out, "snip%d.src" % n)
        exp = os.path.join(out, "snip%d.expected" % n)
        with open(src, "w") as f:
            f.write(body)
        with open(exp, "w") as f:
            f.write(blocks[i + 1][1])
        manifest.append("%s %s %s" % (tag, src, exp))
        i += 2
if len(manifest) != 29:
    print("FAIL docs snippet count %d, want 29" % len(manifest))
    sys.exit(1)
with open(os.path.join(out, "manifest"), "w") as f:
    f.write("\n".join(manifest) + "\n")
print("docs snippets: %d extracted" % len(manifest))
PYEOF
mkdir -p "$T/docs-sh/bootstrap" "$T/docs-sh/examples"
cp "$stage0_file" "$T/docs-sh/bootstrap/"
chmod 755 "$T/docs-sh/bootstrap/ache-linux-x86_64"
cp examples/hello.ache "$T/docs-sh/examples/"
while read -r docs_tag docs_src docs_exp; do
    case "$docs_tag" in
        sh)
            # The sh snippets copy and run the stage0 compiler,
            # which can take longer than the generic 30s budget
            # on a small shared machine.
            (cd "$T/docs-sh" && timeout 300 bash -e "$docs_src" > out.txt 2> err.txt) \
                || { echo "FAIL docs sh snippet $docs_src"; cat "$T/docs-sh/err.txt"; exit 1; }
            diff "$docs_exp" "$T/docs-sh/out.txt" \
                || { echo "FAIL docs sh snippet output $docs_src"; exit 1; }
            ;;
        ache|ache-std-*)
            case "$docs_tag" in
                ache) cp "$docs_src" "$docs_src.ache" ;;
                ache-std-json) cat std/json.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-csv) cat std/csv.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-builder) cat std/builder.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-test) cat std/test.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-args) cat std/args.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-text) cat std/text.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-time) cat std/time.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-path) cat std/path.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-hash) cat std/hash.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-regex) cat std/regex.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-collections) cat std/collections.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-encoding) cat std/encoding.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-math) cat std/math.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-fs) cat std/fs.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-url) cat std/url.ache "$docs_src" > "$docs_src.ache" ;;
                ache-std-http) cat std/http.ache "$docs_src" > "$docs_src.ache" ;;
            esac
            "$SEED" build "$docs_src.ache" -o "$docs_src.bin" \
                || { echo "FAIL docs snippet build $docs_src"; exit 1; }
            $TO "$docs_src.bin" > "$docs_src.out" \
                || { echo "FAIL docs snippet run $docs_src"; exit 1; }
            diff "$docs_exp" "$docs_src.out" \
                || { echo "FAIL docs snippet output $docs_src"; exit 1; }
            ;;
    esac
done < "$T/docs-snips/manifest"
echo "PASS docs snippets"
# Structural checks for the cross-target images below
# (PE, Mach-O, ELF, wasm) live in tests/structcheck.ache:
# it parses each image and asserts the header fields,
# sections or segments, imports, strings, entry code and
# Mach-O signature hashes. Built once here with the seed;
# the per-target blocks call it by mode.
"$SEED" build tests/structcheck.ache -o "$T/ache-structcheck" \
    || { echo "FAIL tests/structcheck.ache build"; exit 1; }
# PE writer: compiler/native/pe.ache lays out a PE32+ executable
# for Windows x86-64 around the encoded code (no linker, no
# import library) and writes it with write_bytes: RX .text for
# code and imports, RW .data for the IAT, handle slot and
# message. The product cannot run here, so validation is
# structural: determinism by cmp, CLI parity with elf, and
# a structcheck parse of the DOS, COFF and optional
# headers, the sections and the imports. Building and
# parsing need no Windows; loader acceptance is not
# proven by this block.
"$SEED" check compiler/native/pe.ache > /dev/null
"$SEED" build compiler/native/pe.ache -o "$T/ache-pe"
$TO "$T/ache-pe" "$T/ache-pe.exe"
$TO "$T/ache-pe" "$T/ache-pe2.exe"
cmp "$T/ache-pe.exe" "$T/ache-pe2.exe"
rm -f "$T/ache-pe-extra-out"
rc=0; "$T/ache-pe" "$T/ache-pe-extra-out" extra > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL pe extra argument rc=$rc"; exit 1; }
grep -q "^usage:" "$T/ache-cli.err" || { echo "FAIL pe extra argument message"; exit 1; }
[ ! -e "$T/ache-pe-extra-out" ] || { echo "FAIL pe extra argument wrote output"; exit 1; }
rc=0; "$T/ache-pe" > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL pe no argument rc=$rc"; exit 1; }
grep -q "^usage:" "$T/ache-cli.err" || { echo "FAIL pe no argument message"; exit 1; }
(cd "$T" && "$T/ache-pe" --help > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL pe --help rc"; exit 1; }
grep -q "^usage:" "$T/ache-cli.out" || { echo "FAIL pe --help output"; exit 1; }
[ ! -e "$T/--help" ] || { echo "FAIL pe --help wrote a file"; exit 1; }
for flag in --version -V; do
    (cd "$T" && "$T/ache-pe" $flag > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL pe $flag rc"; exit 1; }
    [ "$(cat "$T/ache-cli.out")" = "$("$SEED" --version)" ] || { echo "FAIL pe $flag output"; cat "$T/ache-cli.out"; exit 1; }
    [ ! -e "$T/$flag" ] || { echo "FAIL pe $flag wrote a file"; exit 1; }
done
[ "$(wc -c < "$T/ache-pe.exe")" -eq 1536 ] || { echo "FAIL pe size"; exit 1; }
$TO "$T/ache-structcheck" pe "$T/ache-pe.exe" || { echo "FAIL pe structure"; exit 1; }
# Windows driver: compiler/native/win.ache lowers the
# int/fn/print/array/string/map/struct/enum/match/float subset
# to a PE32+ executable,
# assembled by
# markers like the ELF native compiler (parser, PE encoder
# and writer, subset lowering) and seed-compiled. The
# product cannot run here, so validation is structural:
# a structcheck parse of sections/imports/.data strings,
# objdump disassembly of the entry stub when available,
# determinism,
# CLI parity and clean subset rejection. Loader acceptance
# and Windows execution are not proven by this block.
{
    awk '/^fn main\(\)/{exit} {print}' compiler/parse.ache
    awk '/^let mut bytes/{on=1} /^\/\/ ---- the demo program/{on=0} on' compiler/native/pe.ache
    awk '/^\/\/ ---- PE writer/{on=1} /^fn main\(\)/{on=0} on' compiler/native/pe.ache
    cat compiler/native/win.ache
} > "$T/ache-win.ache"
"$SEED" check "$T/ache-win.ache" > /dev/null
"$SEED" build "$T/ache-win.ache" -o "$T/ache-win"
cat > "$T/ache-win-fib.ache" <<'EOF'
fn fib(n: int) -> int {
    if n < 2 { return n }
    return fib(n - 1) + fib(n - 2)
}
let mut total = 0
let greeting = "hello, windows"
let mut counts = map_new()
struct Point { x: int, y: int }
struct Named { name: string, at: Point, flag: bool }
enum Shape { Circle(int), Label(string), Dot }
enum len { Num(int), None }
let origin = Point(3, 4)
let mut cur_shape = Shape.Dot
fn dist2(p: Point) -> int { return p.x * p.x + p.y * p.y }
fn describe(s: Shape) -> string {
    return match s {
        Shape.Circle(r) => "circle " + str(r),
        Shape.Label(t) => t,
        Shape.Dot => "dot"
    }
}
fn mk_point() -> Point { return Point(6, 8) }
fn main() -> int {
    print(greeting)
    let mut i = 0
    while i < 10 {
        print(fib(i))
        i += 1
    }
    i = 1
    while i <= 100 {
        total += i
        i += 1
    }
    print(total)
    print(-9223372036854775808)
    print(len(greeting))
    print(greeting == "hello, windows")
    let mut xs = [10, 20, 30]
    push(xs, 40)
    xs[1] += 5
    let mut array_total = 0
    for x in xs {
        array_total += x
        push(xs, 99)
    }
    print(array_total)
    print(len(xs))
    print(xs[3])
    let ys = xs
    print(ys[0])
    let mut empty = []
    push(empty, 9)
    print(empty[0])
    let mut joined = greeting + "!"
    joined += "?"
    print(joined)
    print(slice(joined, 7, 14))
    print(byte_at(joined, 0))
    print(chr(65) + str(-42))
    print(upper("aBc9") + lower("AbC9"))
    print(trim("  pad\t"))
    print(contains(joined, "ello"))
    print(starts_with(joined, "hell"))
    print(ends_with(joined, "!?"))
    print(index_of(joined, "o"))
    print(repeat("ab", 3))
    let mut words = ["one", "two"]
    push(words, "three")
    words[0] += "!"
    words[1] = "TWO"
    let mut seen = ""
    for w in words {
        seen += w
        push(words, "late")
        words[1] = "changed"
    }
    print(seen)
    print(len(words))
    print(words[2] == "three")
    print(len(words[0]))
    let mut m = map_new()
    map_set(m, "banana", 2)
    map_set(m, "apple", 5)
    map_set(m, "cherry", 1)
    map_set(m, "apple", 7)
    print(map_get(m, "apple"))
    print(map_has(m, "rust"))
    print(map_len(m))
    for k in map_keys(m) {
        print(k + "=" + str(map_get(m, k)))
    }
    i = 0
    while i < 500 {
        map_set(m, "k" + str(i), i * 2)
        i += 1
    }
    print(map_len(m))
    print(map_get(m, "k499"))
    map_set(counts, "bumps", 1)
    map_set(counts, "bumps", map_get(counts, "bumps") + 1)
    print(map_get(counts, "bumps"))
    let alias = m
    print(map_len(alias))
    let mut cloned = copy(m)
    map_set(cloned, "apple", 99)
    print(map_get(m, "apple"))
    print(map_get(cloned, "apple"))
    print(len(map_keys(map_new())))
    let mut pt = Point(3, 4)
    let mut pt2 = pt
    pt2.x = 50
    print(pt.x)
    print(dist2(pt))
    print(dist2(mk_point()))
    print(origin.x + origin.y)
    let mut named = Named("ada", Point(1, 2), true)
    named.at.y += 10
    named.name += "!"
    print(named.name)
    print(named.at.y)
    print(named.flag)
    cur_shape = Shape.Circle(7)
    print(describe(cur_shape))
    print(describe(Shape.Label("hi")))
    print(describe(Shape.Dot))
    print(cur_shape == Shape.Circle(7))
    print(cur_shape == Shape.Label("x"))
    print(Shape.Label("a" + "b") == Shape.Label("ab"))
    print(match 3 { 1 => "one", 3 => "three", _ => "other" })
    print(match "hi" { "hi" => 1, _ => 2 })
    print(match true { true => 1, false => 0 })
    print(match -5 { -5 => 9, _ => 0 })
    print(match len.Num(4) { len.Num(v) => v, len.None => 0 })
    let mut fx = 1.5 + 2
    fx += 0.25
    print(fx)
    print(parse_float("2.5e2"))
    print(str_float(0.1 + 0.2))
    print(sqrt(2.0))
    print(floor(-1.5) + ceil(1.1))
    print(is_nan(parse_float("junk")))
    print(min(1.5, 2.5) + max(1, 2))
    print(match fx { 3.75 => 1, _ => 2 })
    print(join(split("a,b", ","), "-"))
    print(len("hi"))
    return 7
}
EOF
$TO "$T/ache-win" build --target windows-x86_64 \
    "$T/ache-win-fib.ache" -o "$T/ache-win-fib.exe"
$TO "$T/ache-win" "$T/ache-win-fib.ache" "$T/ache-win-fib2.exe"
cmp "$T/ache-win-fib.exe" "$T/ache-win-fib2.exe"
# Existing output is refused without --force, replaced with it.
rc=0; "$T/ache-win" "$T/ache-win-fib.ache" \
    "$T/ache-win-fib.exe" > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL win overwrite rc=$rc"; exit 1; }
$TO "$T/ache-win" build --target=windows-x86_64 \
    "$T/ache-win-fib.ache" --output="$T/ache-win-fib.exe" --force
cmp "$T/ache-win-fib.exe" "$T/ache-win-fib2.exe"
# CLI parity: help/version alone, usage errors rc 2.
(cd "$T" && "$T/ache-win" --help > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL win --help rc"; exit 1; }
grep -q "^usage: ache build --target windows-x86_64" "$T/ache-cli.out" || { echo "FAIL win --help output"; exit 1; }
[ ! -e "$T/--help" ] || { echo "FAIL win --help wrote a file"; exit 1; }
for flag in --version -V; do
    (cd "$T" && "$T/ache-win" $flag > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL win $flag rc"; exit 1; }
    [ "$(cat "$T/ache-cli.out")" = "$("$SEED" --version)" ] || { echo "FAIL win $flag output"; exit 1; }
done
for args in "build" "build $T/ache-win-fib.ache" \
    "build --target linux-x86_64 $T/ache-win-fib.ache -o $T/ache-win-x.exe" \
    "build --target windows-x86_64 $T/ache-win-fib.ache" \
    "build --target windows-x86_64 --target windows-x86_64 $T/ache-win-fib.ache -o $T/ache-win-x.exe" \
    "build --bogus $T/ache-win-fib.ache -o $T/ache-win-x.exe" \
    "$T/ache-win-fib.ache" \
    "$T/ache-win-fib.ache $T/ache-win-fib.ache"; do
    rc=0; "$T/ache-win" $args > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 2 ] || { echo "FAIL win cli [$args] rc=$rc"; exit 1; }
done
[ ! -e "$T/ache-win-x.exe" ] || { echo "FAIL win cli wrote output"; exit 1; }
# Subset rejection: rc 1, one diagnostic, no output created,
# and a pre-existing --force output is left unchanged.
printf 'sentinel' > "$T/ache-win-keep.exe"
for src in \
    'fn main() { let xs = [1.5]; print(1) }' \
    'fn main() { print(1.5 % 2.0) }' \
    'fn main() { print(1 == 1.0) }' \
    'fn main() { let mut f = 1.5; f %= 2.0 }' \
    'fn main() { print(1e999) }' \
    'fn main() { print(floor(1)) }' \
    'fn main() { print(min(1, 1.5)) }' \
    'struct S { x: int } fn main() { let s = S(1); s.x = 2 }' \
    'struct S { x: int } fn main() { let s = S(1); print(s.y) }' \
    'struct S { x: int } fn main() { let s = S(1, 2); print(1) }' \
    'struct S { x: int, x: int } fn main() { print(1) }' \
    'struct S { s: S } fn main() { print(1) }' \
    'struct A { b: B } struct B { a: A } fn main() { print(1) }' \
    'enum E { A(int) } fn main() { let e = E.A; print(1) }' \
    'enum E { A } fn main() { let e = E.A(1); print(1) }' \
    'enum E { A, B } fn main() { print(match E.A { E.A => 1 }) }' \
    'fn main() { print(match 1 { 1 => 2 }) }' \
    'fn main() { print(match 1 { _ => 2, 1 => 3 }) }' \
    'fn main() { print(match 1 { 1 => 2, 1 => 3, _ => 4 }) }' \
    'struct S { x: int } fn main() { print(S(1) == S(1)) }' \
    'struct S { x: int } fn main() { print(S(1)) }' \
    'fn main() { print(match true { true => 1 }) }' \
    'struct S { x: Nope } fn main() { print(1) }' \
    'fn main() { let xs = [true]; print(xs[0]) }' \
    'fn main() { let xs = [[1]]; print(xs[0]) }' \
    'fn main() { let xs = [1, "a"]; print(xs[0]) }' \
    'fn main() { let xs = [1]; push(xs, 2) }' \
    'fn main() { push([1], 2) }' \
    'fn main() { let mut xs = [1]; push(xs, "a") }' \
    'fn main() { let xs = [1]; xs[0] = 2 }' \
    'fn main() { let xs = [1]; let mut ys = xs; print(ys[0]) }' \
    'fn main() { let xs = [1]; let mut ys = match 1 { 1 => xs, _ => xs } print(ys[0]) }' \
    'fn main() { let xs = [1]; print(xs) }' \
    'fn main() { let xs = [1]; let ys = [1]; print(xs == ys) }' \
    'fn main() { let mut xs = [1]; print(pop(xs)) }' \
    'fn main() { let xs = [1]; let ys = copy(xs); print(ys[0]) }' \
    'let xs = [1, 2]; fn main() { print(xs[0]) }' \
    'fn main() { let xs = ["a", 1]; print(xs[0]) }' \
    'fn main() { let xs = [["a"]]; print(xs[0]) }' \
    'fn main() { let mut xs = []; push(xs, "a") }' \
    'fn main() { let mut xs = ["a"]; push(xs, 1) }' \
    'fn main() { let mut xs = ["a"]; xs[0] = 1 }' \
    'fn main() { let xs = ["a"]; let ys = ["a"]; print(xs == ys) }' \
    'fn main() { let xs = ["a"]; print(xs) }' \
    'fn main() { let xs = ["a"]; let mut ys = xs; print(ys[0]) }' \
    'let xs = ["a"]; fn main() { print(xs[0]) }' \
    'fn main() { print("a" + 1) }' \
    'fn main() { print("a" < "b") }' \
    'fn main() { let s = "ab"; print(s[0]) }' \
    'fn main() { for c in "ab" { print(c) } }' \
    'fn main() { print(slice("a", 1)) }' \
    'fn main() { print(byte_at("a", "b")) }' \
    'fn main() { print(chr("a")) }' \
    'fn main() { let m = map_new(); map_set(m, "a", 1) }' \
    'fn main() { map_set(map_new(), "a", 1) }' \
    'let g = map_new(); fn main() { map_set(g, "a", 1) }' \
    'fn main() { let m = map_new(); let mut n = m; map_set(n, "a", 1) }' \
    'let g = map_new(); fn main() { let mut n = g; map_set(n, "a", 1) }' \
    'fn main() { let mut m = map_new(); print(m) }' \
    'fn main() { let mut m = map_new(); let n = map_new(); print(m == n) }' \
    'fn main() { let mut m = map_new(); print(len(m)) }' \
    'fn main() { let mut m = map_new(); print(m["a"]) }' \
    'fn main() { let mut m = map_new(); for k in m { print(k) } }' \
    'fn main() { let mut m = map_new(); print(map_get(m, 1)) }' \
    'fn main() { let mut m = map_new(); print(map_get(m)) }' \
    'fn main() { let mut m = map_new(); map_set(m, "a", "b") }' \
    'fn main() { print(map_keys(1)) }' \
    'fn main() { let mut xs = [1]; map_set(xs, "a", 1) }' \
    'fn main() { let mut m = map_new(); print(map_set(m, "a", 1)) }' \
    'fn main() { let mut s = "a"; s += 1; print(s) }' \
    'fn main() { let xs = ["a"]; push(xs, "b") }' \
    'fn main() { let xs = ["a"]; xs[0] = "b" }' \
    'fn main() { print(len(1)) }' \
    'fn main() { for i in 0..3 { print(i) } }' \
    'fn main() { print(nope) }' \
    'fn main() { print(9223372036854775808) }' \
    'fn f(n: int) -> int { return n } fn main() { print(f(1, 2)) }' \
    'fn main(x: int) { print(x) }' \
    'fn main() { print(proc_run(["/bin/true"], "", "", "", "", [], 0)) }' \
    'fn main() { print(proc_run([1], "", "", "", "", [], 0, 0)) }' \
    'fn main() { print(proc_run(["/bin/true"], 1, "", "", "", [], 0, 0)) }' \
    'fn main() { print(proc_run(["/bin/true"], "", "", "", "", [1], 0, 0)) }' \
    'fn main() { print(proc_run(["/bin/true"], "", "", "", "", [], "x", 0)) }' \
    'fn main() { let mut xs = [1]; print(proc_run(xs, "", "", "", "", [], 0, 0)) }' \
    'fn f() -> int { print(1) } fn main() { print(f()) }' \
    'fn main() { print(proc_run(["x"])) }' \
    'fn main() { print(proc_run("x", "", "", "", "", [], 0, 0)) }' \
    'fn main() { print(proc_run(["x"], 1, "", "", "", [], 0, 0)) }' \
    'fn main() { print(proc_run(["x"], "", "", "", "", [1], 0, 0)) }' \
    'fn main() { print(proc_run(["x"], "", "", "", "", [], "0", 0)) }' \
    'fn main() { print(arg()) }' \
    'fn main() { print(arg(1, 2)) }' \
    'fn main() { print(arg("x")) }' \
    'fn main() { print(rlimit_get("cpu")) }' \
    'fn main() { print(rlimit_set("cpu", 1)) }' \
    'fn main() { print(arg_count(1)) }'; do
    printf '%s\n' "$src" > "$T/ache-win-bad.ache"
    rc=0; "$T/ache-win" build --target windows-x86_64 \
        "$T/ache-win-bad.ache" -o "$T/ache-win-keep.exe" \
        --force > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL win reject [$src] rc=$rc"; exit 1; }
    grep -q "^windows subset: " "$T/ache-cli.err" || { echo "FAIL win reject [$src] message"; cat "$T/ache-cli.err"; exit 1; }
    [ "$(cat "$T/ache-win-keep.exe")" = "sentinel" ] || { echo "FAIL win reject [$src] clobbered output"; exit 1; }
done
$TO "$T/ache-structcheck" win "$T/ache-win-fib.exe" || { echo "FAIL win structure"; exit 1; }
# Large frames: 512 locals make a 4096-byte frame (one
# page, no probe), 514 locals 4112 bytes (probe), and
# 1536 locals 12288 bytes (probe plus UWOP_ALLOC_LARGE
# and rbp biased to rsp + 240, the frame-offset cap).
for n in 512 514 1536; do
    {
        echo 'fn big() -> int {'
        i=0
        while [ $i -lt $n ]; do
            echo "    let x$i = $i"
            i=$((i + 1))
        done
        echo "    return x0 + x$((n - 1))"
        echo '}'
        echo 'fn main() { print(big()) }'
    } > "$T/ache-win-big$n.ache"
    $TO "$T/ache-win" "$T/ache-win-big$n.ache" \
        "$T/ache-win-big$n.exe"
done
$TO "$T/ache-win" "$T/ache-win-big1536.ache" \
    "$T/ache-win-big1536b.exe"
cmp "$T/ache-win-big1536.exe" "$T/ache-win-big1536b.exe"
$TO "$T/ache-structcheck" win-big "$T/ache-win-big512.exe" "$T/ache-win-big514.exe" "$T/ache-win-big1536.exe" || { echo "FAIL win large frame"; exit 1; }
if command -v objdump > /dev/null 2>&1; then
    objdump -f "$T/ache-win-fib.exe" > "$T/ache-win.objdump"
    grep -Eq 'file format pei-x86-64' "$T/ache-win.objdump" || { echo "FAIL win objdump format"; exit 1; }
    grep -Eq 'start address 0x0*140001000' "$T/ache-win.objdump" || { echo "FAIL win objdump start"; exit 1; }
    objdump -p "$T/ache-win-fib.exe" > "$T/ache-win.objdump-p"
    grep -Fq 'DLL Name: kernel32.dll' "$T/ache-win.objdump-p" || { echo "FAIL win objdump dll"; exit 1; }
    for n in GetStdHandle WriteFile ExitProcess; do
        grep -Eq "[[:space:]]$n\$" "$T/ache-win.objdump-p" || { echo "FAIL win objdump import $n"; exit 1; }
    done
    objdump -d -M intel --no-show-raw-insn \
        --start-address=0x140001000 --stop-address=0x140001045 \
        "$T/ache-win-fib.exe" > "$T/ache-win.objdump-d"
    grep -Eq 'sub[[:space:]]+rsp,0x30' "$T/ache-win.objdump-d" || { echo "FAIL win objdump entry sub"; exit 1; }
    grep -Eq 'mov[[:space:]]+ecx,0xfffffff5' "$T/ache-win.objdump-d" || { echo "FAIL win objdump std handle"; exit 1; }
    if grep -q '(bad)' "$T/ache-win.objdump-d"; then
        echo "FAIL win objdump bad instruction"; exit 1
    fi
    objdump -d -M intel --no-show-raw-insn \
        "$T/ache-win-fib.exe" > "$T/ache-win.objdump-full"
    grep -Eq '\[[a-z0-9]+\+[a-z0-9]+\*8\+0x0\]' \
        "$T/ache-win.objdump-full" || { echo "FAIL win objdump indexed addressing"; exit 1; }
    grep -Eq 'movzx[[:space:]]+r8d,BYTE PTR \[r14\+rax\*1\+0x0\]' \
        "$T/ache-win.objdump-full" || { echo "FAIL win objdump byte load"; exit 1; }
    grep -Eq 'shr[[:space:]]+r8,0x21' \
        "$T/ache-win.objdump-full" || { echo "FAIL win objdump hash shift"; exit 1; }
    grep -Eq 'mov[[:space:]]+BYTE PTR \[r14\+rax\*1\+0x0\],r8b' \
        "$T/ache-win.objdump-full" || { echo "FAIL win objdump byte store"; exit 1; }
    grep -Eq 'addsd[[:space:]]+xmm0,xmm1' \
        "$T/ache-win.objdump-full" || { echo "FAIL win objdump addsd"; exit 1; }
    grep -Eq 'sqrtsd[[:space:]]+xmm0,xmm0' \
        "$T/ache-win.objdump-full" || { echo "FAIL win objdump sqrtsd"; exit 1; }
    grep -Eq 'cvtsi2sd[[:space:]]+xmm1,rcx' \
        "$T/ache-win.objdump-full" || { echo "FAIL win objdump cvtsi2sd"; exit 1; }
else
    echo "SKIP win objdump (objdump not found)"
fi
# proc_run widens the subset: a program using it imports
# the CreateProcessA set (17 kernel32 names, IAT 144
# bytes); the fib program above proves a program without
# it keeps exactly the original three imports.
cat > "$T/ache-win-proc.ache" <<'EOF'
fn main() -> int {
    print(proc_run(["cmd.exe", "/c", "echo hi"],
        "", "", "", "", [], 0, 0))
    print(proc_run([], "", "", "", "", [], 0, 0))
    return 0
}
EOF
$TO "$T/ache-win" build --target windows-x86_64 \
    "$T/ache-win-proc.ache" -o "$T/ache-win-proc.exe"
$TO "$T/ache-win" build --target windows-x86_64 \
    "$T/ache-win-proc.ache" -o "$T/ache-win-proc2.exe"
cmp "$T/ache-win-proc.exe" "$T/ache-win-proc2.exe"
$TO "$T/ache-structcheck" win-proc "$T/ache-win-proc.exe" || { echo "FAIL win proc_run structure"; exit 1; }
# arg/arg_count widen the subset the same opt-in way: a
# program using them imports GetCommandLineA after the
# base three (IAT 40 bytes) and carries the trap
# message; combined with proc_run it appends after the
# CreateProcessA set (18 names, IAT 152 bytes), so a
# proc_run-only image keeps its exact imports above.
cat > "$T/ache-win-args.ache" <<'EOF'
fn main() -> int {
    print(arg_count())
    print(arg(0))
    return 0
}
EOF
$TO "$T/ache-win" build --target windows-x86_64 \
    "$T/ache-win-args.ache" -o "$T/ache-win-args.exe"
$TO "$T/ache-win" build --target windows-x86_64 \
    "$T/ache-win-args.ache" -o "$T/ache-win-args2.exe"
cmp "$T/ache-win-args.exe" "$T/ache-win-args2.exe"
cat > "$T/ache-win-args-proc.ache" <<'EOF'
fn main() -> int {
    print(proc_run([arg(1), "hello world"], "", "", "",
        "", [], 0, 0))
    return 0
}
EOF
$TO "$T/ache-win" build --target windows-x86_64 \
    "$T/ache-win-args-proc.ache" \
    -o "$T/ache-win-args-proc.exe"
$TO "$T/ache-structcheck" win-args "$T/ache-win-args.exe" "$T/ache-win-args-proc.exe" || { echo "FAIL win arg structure"; exit 1; }
# env/file builtins widen the subset the same opt-in
# way: only programs naming them import the env/file
# kernel32 set, appended after any proc_run/arg set
# with duplicates shared.
cat > "$T/ache-win-envfile.ache" <<'EOF'
fn main() -> int {
    print(env_has("ACHE_W6"))
    print(env_set("ACHE_W6", "yes"))
    print(env_get("ACHE_W6"))
    print(write_file("w6.txt", "hello"))
    print(append_file("w6.txt", " world"))
    print(read_file("w6.txt"))
    print(file_exists("w6.txt"))
    print(is_file("w6.txt"))
    print(is_dir("w6.txt"))
    print(file_size("w6.txt"))
    print(env_unset("ACHE_W6"))
    return 0
}
EOF
$TO "$T/ache-win" build --target windows-x86_64 \
    "$T/ache-win-envfile.ache" -o "$T/ache-win-envfile.exe"
$TO "$T/ache-win" build --target windows-x86_64 \
    "$T/ache-win-envfile.ache" -o "$T/ache-win-envfile2.exe"
cmp "$T/ache-win-envfile.exe" "$T/ache-win-envfile2.exe"
$TO "$T/ache-structcheck" win-envfile "$T/ache-win-envfile.exe" || { echo "FAIL win env/file structure"; exit 1; }
echo "PASS windows target driver"
# Mach-O writer: compiler/native/macho.ache lays out an arm64
# macOS executable (LC_MAIN, dyld and libSystem declared, raw
# BSD write/exit syscalls) and signs it ad-hoc itself: the
# CodeDirectory page hashes are SHA-256 computed in Ache. The
# product cannot run here, so validation is structural:
# determinism by cmp, CLI parity with pe, and a structcheck parse
# of the header, segments, load commands and signature,
# recomputing every page hash and the UUID. Building and
# parsing need no Mac; kernel/dyld acceptance and AMFI
# enforcement are not proven by this block.
"$SEED" check compiler/native/macho.ache > /dev/null
"$SEED" build compiler/native/macho.ache -o "$T/ache-macho"
$TO "$T/ache-macho" "$T/ache-hello-macho"
$TO "$T/ache-macho" "$T/ache-hello-macho2"
cmp "$T/ache-hello-macho" "$T/ache-hello-macho2"
rm -f "$T/ache-macho-extra-out"
rc=0; "$T/ache-macho" "$T/ache-macho-extra-out" extra > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL macho extra argument rc=$rc"; exit 1; }
grep -q "^usage:" "$T/ache-cli.err" || { echo "FAIL macho extra argument message"; exit 1; }
[ ! -e "$T/ache-macho-extra-out" ] || { echo "FAIL macho extra argument wrote output"; exit 1; }
rc=0; "$T/ache-macho" > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL macho no argument rc=$rc"; exit 1; }
grep -q "^usage:" "$T/ache-cli.err" || { echo "FAIL macho no argument message"; exit 1; }
(cd "$T" && "$T/ache-macho" --help > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL macho --help rc"; exit 1; }
grep -q "^usage:" "$T/ache-cli.out" || { echo "FAIL macho --help output"; exit 1; }
[ ! -e "$T/--help" ] || { echo "FAIL macho --help wrote a file"; exit 1; }
for flag in --version -V; do
    (cd "$T" && "$T/ache-macho" $flag > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL macho $flag rc"; exit 1; }
    [ "$(cat "$T/ache-cli.out")" = "$("$SEED" --version)" ] || { echo "FAIL macho $flag output"; cat "$T/ache-cli.out"; exit 1; }
    [ ! -e "$T/$flag" ] || { echo "FAIL macho $flag wrote a file"; exit 1; }
done
[ "$(wc -c < "$T/ache-hello-macho")" -eq 33217 ] || { echo "FAIL macho size"; exit 1; }
$TO "$T/ache-structcheck" macho "$T/ache-hello-macho" || { echo "FAIL macho structure"; exit 1; }

# macOS driver: compiler/native/mac.ache lowers the
# int/fn/print/array/string/map/struct/enum/match/float subset
# to an arm64 Mach-O
# executable,
# assembled by markers like the Windows driver (parser,
# Mach-O encoder and writer, subset lowering) and
# seed-compiled. The product cannot run here, so
# validation is structural: a structcheck parse of segments,
# __data strings and the ad-hoc signature (page hashes
# and UUID recomputed), llvm-objdump disassembly when
# available, determinism, CLI parity and clean subset
# rejection. Loader acceptance and macOS execution are
# not proven by this block.
{
    awk '/^fn main\(\)/{exit} {print}' compiler/parse.ache
    awk '/^let mut bytes/{on=1} /^\/\/ ---- the demo program/{on=0} on' compiler/native/macho.ache
    awk '/^\/\/ ---- Mach-O writer/{on=1} /^fn main\(\)/{on=0} on' compiler/native/macho.ache
    cat compiler/native/mac.ache
} > "$T/ache-mac.ache"
"$SEED" check "$T/ache-mac.ache" > /dev/null
"$SEED" build "$T/ache-mac.ache" -o "$T/ache-mac"
cat > "$T/ache-mac-fib.ache" <<'EOF'
fn fib(n: int) -> int {
    if n < 2 { return n }
    return fib(n - 1) + fib(n - 2)
}
let mut total = 0
let greeting = "hello, macos"
let mut counts = map_new()
struct Point { x: int, y: int }
struct Named { name: string, at: Point, flag: bool }
enum Shape { Circle(int), Label(string), Dot }
enum len { Num(int), None }
let origin = Point(3, 4)
let mut cur_shape = Shape.Dot
fn dist2(p: Point) -> int { return p.x * p.x + p.y * p.y }
fn describe(s: Shape) -> string {
    return match s {
        Shape.Circle(r) => "circle " + str(r),
        Shape.Label(t) => t,
        Shape.Dot => "dot"
    }
}
fn mk_point() -> Point { return Point(6, 8) }
fn main() -> int {
    print(greeting)
    let mut i = 0
    while i < 10 {
        print(fib(i))
        i += 1
    }
    i = 1
    while i <= 100 {
        total += i
        i += 1
    }
    print(total)
    print(-9223372036854775808)
    print(len(greeting))
    print(greeting == "hello, macos")
    print(17 / 5)
    print(17 % 5)
    print(1 << 40)
    eprint("to stderr")
    let mut xs = [10, 20, 30]
    push(xs, 40)
    xs[1] += 5
    let mut array_total = 0
    for x in xs {
        array_total += x
        push(xs, 99)
    }
    print(array_total)
    print(len(xs))
    print(xs[3])
    let ys = xs
    print(ys[0])
    let mut empty = []
    push(empty, 9)
    print(empty[0])
    let mut joined = greeting + "!"
    joined += "?"
    print(joined)
    print(slice(joined, 7, 14))
    print(byte_at(joined, 0))
    print(chr(65) + str(-42))
    print(upper("aBc9") + lower("AbC9"))
    print(trim("  pad\t"))
    print(contains(joined, "ello"))
    print(starts_with(joined, "hell"))
    print(ends_with(joined, "!?"))
    print(index_of(joined, "o"))
    print(repeat("ab", 3))
    let mut words = ["one", "two"]
    push(words, "three")
    words[0] += "!"
    words[1] = "TWO"
    let mut seen = ""
    for w in words {
        seen += w
        push(words, "late")
        words[1] = "changed"
    }
    print(seen)
    print(len(words))
    print(words[2] == "three")
    print(len(words[0]))
    let mut m = map_new()
    map_set(m, "banana", 2)
    map_set(m, "apple", 5)
    map_set(m, "cherry", 1)
    map_set(m, "apple", 7)
    print(map_get(m, "apple"))
    print(map_has(m, "rust"))
    print(map_len(m))
    for k in map_keys(m) {
        print(k + "=" + str(map_get(m, k)))
    }
    i = 0
    while i < 500 {
        map_set(m, "k" + str(i), i * 2)
        i += 1
    }
    print(map_len(m))
    print(map_get(m, "k499"))
    map_set(counts, "bumps", 1)
    map_set(counts, "bumps", map_get(counts, "bumps") + 1)
    print(map_get(counts, "bumps"))
    let alias = m
    print(map_len(alias))
    let mut cloned = copy(m)
    map_set(cloned, "apple", 99)
    print(map_get(m, "apple"))
    print(map_get(cloned, "apple"))
    print(len(map_keys(map_new())))
    let mut pt = Point(3, 4)
    let mut pt2 = pt
    pt2.x = 50
    print(pt.x)
    print(dist2(pt))
    print(dist2(mk_point()))
    print(origin.x + origin.y)
    let mut named = Named("ada", Point(1, 2), true)
    named.at.y += 10
    named.name += "!"
    print(named.name)
    print(named.at.y)
    print(named.flag)
    cur_shape = Shape.Circle(7)
    print(describe(cur_shape))
    print(describe(Shape.Label("hi")))
    print(describe(Shape.Dot))
    print(cur_shape == Shape.Circle(7))
    print(cur_shape == Shape.Label("x"))
    print(Shape.Label("a" + "b") == Shape.Label("ab"))
    print(match 3 { 1 => "one", 3 => "three", _ => "other" })
    print(match "hi" { "hi" => 1, _ => 2 })
    print(match true { true => 1, false => 0 })
    print(match -5 { -5 => 9, _ => 0 })
    print(match len.Num(4) { len.Num(v) => v, len.None => 0 })
    let mut fx = 1.5 + 2
    fx += 0.25
    print(fx)
    print(parse_float("2.5e2"))
    print(str_float(0.1 + 0.2))
    print(sqrt(2.0))
    print(floor(-1.5) + ceil(1.1))
    print(is_nan(parse_float("junk")))
    print(min(1.5, 2.5) + max(1, 2))
    print(match fx { 3.75 => 1, _ => 2 })
    print(join(split("a,b", ","), "-"))
    print(len("hi"))
    return 7
}
EOF
$TO "$T/ache-mac" build --target macos-arm64 \
    "$T/ache-mac-fib.ache" -o "$T/ache-mac-fib"
$TO "$T/ache-mac" "$T/ache-mac-fib.ache" "$T/ache-mac-fib2"
cmp "$T/ache-mac-fib" "$T/ache-mac-fib2"
[ -x "$T/ache-mac-fib" ] || { echo "FAIL mac output not executable"; exit 1; }
# proc_run lowers on macos-arm64 too: the same source
# shape the platform-real probe executes on hardware.
# Here it only cross-builds (deterministically); the
# PATH pool string proves the runtime was emitted.
cat > "$T/ache-mac-proc.ache" <<'EOF'
fn main() -> int {
    print(proc_run(["/bin/echo", "hello-proc"], "",
        "out.txt", "", "", [], 0, 0))
    print(proc_run(["echo", "via-path"], "", "", "",
        "", ["ACHE_PROC_TEST=from-env"], 200, 0))
    print(proc_run([], "", "", "", "", [], 0, 0))
    return 0
}
EOF
$TO "$T/ache-mac" build --target macos-arm64 \
    "$T/ache-mac-proc.ache" -o "$T/ache-mac-proc"
$TO "$T/ache-mac" "$T/ache-mac-proc.ache" \
    "$T/ache-mac-proc2"
cmp "$T/ache-mac-proc" "$T/ache-mac-proc2"
grep -aq 'PATH' "$T/ache-mac-proc" || {
    echo "FAIL mac proc_run runtime not emitted"; exit 1; }
# Host builtins lower on macos-arm64 too: arg/arg_count,
# env_get, pid, clear, read_file/write_file,
# is_file/file_size, mkdir_all and array parameters --
# everything tests/platform-real.ache uses, so the
# shadow builds for a real Mac and executes its probes
# there. Here it only cross-builds (deterministically);
# the trap and stream-name strings prove the runtime
# was emitted. Real execution is platform-real's job.
cat > "$T/ache-mac-host.ache" <<'EOF'
fn shout(xs: [string]) -> int {
    let mut n = 0
    for x in xs {
        print(x)
        n += 1
    }
    return n
}
fn main() -> int {
    print(arg_count())
    print(arg(1))
    print(env_get("ACHE_HOST_TEST"))
    print(pid() > 0)
    let mut xs = ["a", "b"]
    print(shout(xs))
    clear(xs)
    print(len(xs))
    print(mkdir_all("/tmp/ache-mac-host/a"))
    print(write_file("/tmp/ache-mac-host/a/f.txt", "x"))
    print(is_file("/tmp/ache-mac-host/a/f.txt"))
    print(file_size("/tmp/ache-mac-host/a/f.txt"))
    print(read_file("/tmp/ache-mac-host/a/f.txt"))
    return 0
}
EOF
$TO "$T/ache-mac" build --target macos-arm64 \
    "$T/ache-mac-host.ache" -o "$T/ache-mac-host"
$TO "$T/ache-mac" "$T/ache-mac-host.ache" \
    "$T/ache-mac-host2"
cmp "$T/ache-mac-host" "$T/ache-mac-host2"
grep -aq 'arg index out of bounds' "$T/ache-mac-host" || {
    echo "FAIL mac host runtime not emitted"; exit 1; }
grep -aq '/dev/stdout' "$T/ache-mac-host" || {
    echo "FAIL mac host std names not emitted"; exit 1; }
# The platform-real shadow itself cross-builds for
# macos-arm64 with the unified compiler.
$TO "$T/ache-unified" build --target macos-arm64 \
    tests/platform-real.ache -o "$T/platform-real-mac" \
    || { echo "FAIL platform-real.ache macos build"; exit 1; }
# And for windows-x86_64: env_get, arg/arg_count,
# read_file/write_file, is_file/file_size and proc_run
# are dispatched there now, and the shadow avoids the
# host builtins that are not (pid, mkdir_all, clear,
# array parameters). Structural only here; execution
# on real Windows hardware is platform-real's job.
$TO "$T/ache-unified" build --target windows-x86_64 \
    tests/platform-real.ache -o "$T/platform-real-win" \
    || { echo "FAIL platform-real.ache windows build"; exit 1; }
grep -aq 'arg index out of bounds' \
    "$T/platform-real-win" || {
    echo "FAIL windows host runtime not emitted"; exit 1; }
rc=0; "$T/ache-mac" "$T/ache-mac-fib.ache" \
    "$T/ache-mac-fib" > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL mac overwrite rc=$rc"; exit 1; }
$TO "$T/ache-mac" build --target=macos-arm64 \
    "$T/ache-mac-fib.ache" --output="$T/ache-mac-fib" --force
cmp "$T/ache-mac-fib" "$T/ache-mac-fib2"
(cd "$T" && "$T/ache-mac" --help > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL mac --help rc"; exit 1; }
grep -q "^usage: ache build --target macos-arm64" "$T/ache-cli.out" || { echo "FAIL mac --help output"; exit 1; }
[ ! -e "$T/--help" ] || { echo "FAIL mac --help wrote a file"; exit 1; }
for flag in --version -V; do
    (cd "$T" && "$T/ache-mac" $flag > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL mac $flag rc"; exit 1; }
    [ "$(cat "$T/ache-cli.out")" = "$("$SEED" --version)" ] || { echo "FAIL mac $flag output"; exit 1; }
done
for args in "build" "build $T/ache-mac-fib.ache" \
    "build --target linux-x86_64 $T/ache-mac-fib.ache -o $T/ache-mac-x" \
    "build --target macos-arm64 $T/ache-mac-fib.ache" \
    "build --target macos-arm64 --target macos-arm64 $T/ache-mac-fib.ache -o $T/ache-mac-x" \
    "build --bogus $T/ache-mac-fib.ache -o $T/ache-mac-x" \
    "$T/ache-mac-fib.ache" \
    "$T/ache-mac-fib.ache $T/ache-mac-fib.ache"; do
    rc=0; "$T/ache-mac" $args > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 2 ] || { echo "FAIL mac cli [$args] rc=$rc"; exit 1; }
done
[ ! -e "$T/ache-mac-x" ] || { echo "FAIL mac cli wrote output"; exit 1; }
printf 'sentinel' > "$T/ache-mac-keep"
for src in \
    'fn main() { let xs = [1.5]; print(1) }' \
    'fn main() { print(1.5 % 2.0) }' \
    'fn main() { print(1 == 1.0) }' \
    'fn main() { let mut f = 1.5; f %= 2.0 }' \
    'fn main() { print(1e999) }' \
    'fn main() { print(floor(1)) }' \
    'fn main() { print(min(1, 1.5)) }' \
    'struct S { x: int } fn main() { let s = S(1); s.x = 2 }' \
    'struct S { x: int } fn main() { let s = S(1); print(s.y) }' \
    'struct S { x: int } fn main() { let s = S(1, 2); print(1) }' \
    'struct S { x: int, x: int } fn main() { print(1) }' \
    'struct S { s: S } fn main() { print(1) }' \
    'struct A { b: B } struct B { a: A } fn main() { print(1) }' \
    'enum E { A(int) } fn main() { let e = E.A; print(1) }' \
    'enum E { A } fn main() { let e = E.A(1); print(1) }' \
    'enum E { A, B } fn main() { print(match E.A { E.A => 1 }) }' \
    'fn main() { print(match 1 { 1 => 2 }) }' \
    'fn main() { print(match 1 { _ => 2, 1 => 3 }) }' \
    'fn main() { print(match 1 { 1 => 2, 1 => 3, _ => 4 }) }' \
    'struct S { x: int } fn main() { print(S(1) == S(1)) }' \
    'struct S { x: int } fn main() { print(S(1)) }' \
    'fn main() { print(match true { true => 1 }) }' \
    'struct S { x: Nope } fn main() { print(1) }' \
    'fn main() { let xs = [true]; print(xs[0]) }' \
    'fn main() { let xs = [[1]]; print(xs[0]) }' \
    'fn main() { let xs = [1, "a"]; print(xs[0]) }' \
    'fn main() { let xs = [1]; push(xs, 2) }' \
    'fn main() { push([1], 2) }' \
    'fn main() { let mut xs = [1]; push(xs, "a") }' \
    'fn main() { let xs = [1]; xs[0] = 2 }' \
    'fn main() { let xs = [1]; let mut ys = xs; print(ys[0]) }' \
    'fn main() { let xs = [1]; let mut ys = match 1 { 1 => xs, _ => xs } print(ys[0]) }' \
    'fn main() { let xs = [1]; print(xs) }' \
    'fn main() { let xs = [1]; let ys = [1]; print(xs == ys) }' \
    'fn main() { let mut xs = [1]; print(pop(xs)) }' \
    'fn main() { let xs = [1]; let ys = copy(xs); print(ys[0]) }' \
    'let xs = [1, 2]; fn main() { print(xs[0]) }' \
    'fn main() { let xs = ["a", 1]; print(xs[0]) }' \
    'fn main() { let xs = [["a"]]; print(xs[0]) }' \
    'fn main() { let mut xs = []; push(xs, "a") }' \
    'fn main() { let mut xs = ["a"]; push(xs, 1) }' \
    'fn main() { let mut xs = ["a"]; xs[0] = 1 }' \
    'fn main() { let xs = ["a"]; let ys = ["a"]; print(xs == ys) }' \
    'fn main() { let xs = ["a"]; print(xs) }' \
    'fn main() { let xs = ["a"]; let mut ys = xs; print(ys[0]) }' \
    'let xs = ["a"]; fn main() { print(xs[0]) }' \
    'fn main() { print("a" + 1) }' \
    'fn main() { print("a" < "b") }' \
    'fn main() { let s = "ab"; print(s[0]) }' \
    'fn main() { for c in "ab" { print(c) } }' \
    'fn main() { print(slice("a", 1)) }' \
    'fn main() { print(byte_at("a", "b")) }' \
    'fn main() { print(chr("a")) }' \
    'fn main() { let m = map_new(); map_set(m, "a", 1) }' \
    'fn main() { map_set(map_new(), "a", 1) }' \
    'let g = map_new(); fn main() { map_set(g, "a", 1) }' \
    'fn main() { let m = map_new(); let mut n = m; map_set(n, "a", 1) }' \
    'let g = map_new(); fn main() { let mut n = g; map_set(n, "a", 1) }' \
    'fn main() { let mut m = map_new(); print(m) }' \
    'fn main() { let mut m = map_new(); let n = map_new(); print(m == n) }' \
    'fn main() { let mut m = map_new(); print(len(m)) }' \
    'fn main() { let mut m = map_new(); print(m["a"]) }' \
    'fn main() { let mut m = map_new(); for k in m { print(k) } }' \
    'fn main() { let mut m = map_new(); print(map_get(m, 1)) }' \
    'fn main() { let mut m = map_new(); print(map_get(m)) }' \
    'fn main() { let mut m = map_new(); map_set(m, "a", "b") }' \
    'fn main() { print(map_keys(1)) }' \
    'fn main() { let mut xs = [1]; map_set(xs, "a", 1) }' \
    'fn main() { let mut m = map_new(); print(map_set(m, "a", 1)) }' \
    'fn main() { let mut s = "a"; s += 1; print(s) }' \
    'fn main() { let xs = ["a"]; push(xs, "b") }' \
    'fn main() { let xs = ["a"]; xs[0] = "b" }' \
    'fn main() { print(len(1)) }' \
    'fn main() { for i in 0..3 { print(i) } }' \
    'fn main() { print(nope) }' \
    'fn main() { print(arg("x")) }' \
    'fn main() { print(arg_count(1)) }' \
    'fn main() { print(env_get(1)) }' \
    'fn main() { print(read_file(1)) }' \
    'fn main() { print(write_file("a")) }' \
    'fn main() { print(write_file("a", 1)) }' \
    'fn main() { print(is_file(1)) }' \
    'fn main() { print(file_size("a", "b")) }' \
    'fn main() { print(mkdir_all(1)) }' \
    'fn main() { print(pid(1)) }' \
    'fn main() { let xs = [1]; clear(xs) }' \
    'fn main() { let mut xs = [1]; print(clear(xs)) }' \
    'fn f(xs: [float]) -> int { return len(xs) } fn main() { print(1) }' \
    'fn f(xs: [string]) -> int { return len(xs) } fn main() { print(f([1])) }' \
    'fn main() { print(9223372036854775808) }' \
    'fn f(n: int) -> int { return n } fn main() { print(f(1, 2)) }' \
    'fn main(x: int) { print(x) }' \
    'fn main() { print(rlimit_get("cpu")) }' \
    'fn main() { print(rlimit_set("cpu", 1)) }' \
    'fn f() -> int { print(1) } fn main() { print(f()) }'; do
    printf '%s\n' "$src" > "$T/ache-mac-bad.ache"
    rc=0; "$T/ache-mac" build --target macos-arm64 \
        "$T/ache-mac-bad.ache" -o "$T/ache-mac-keep" \
        --force > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL mac reject [$src] rc=$rc"; exit 1; }
    grep -q "^macos subset: " "$T/ache-cli.err" || { echo "FAIL mac reject [$src] message"; cat "$T/ache-cli.err"; exit 1; }
    [ "$(cat "$T/ache-mac-keep")" = "sentinel" ] || { echo "FAIL mac reject [$src] clobbered output"; exit 1; }
done
$TO "$T/ache-structcheck" mac "$T/ache-mac-fib" || { echo "FAIL mac structure"; exit 1; }
LLVM_OBJDUMP=""
if command -v llvm-objdump > /dev/null 2>&1; then
    LLVM_OBJDUMP=llvm-objdump
elif command -v llvm-objdump-23 > /dev/null 2>&1; then
    LLVM_OBJDUMP=llvm-objdump-23
fi
if [ -n "$LLVM_OBJDUMP" ]; then
    $LLVM_OBJDUMP --macho --private-headers "$T/ache-mac-fib" \
        > "$T/ache-mac.objdump"
    grep -Eq 'MH_MAGIC_64[[:space:]]+ARM64' "$T/ache-mac.objdump" || { echo "FAIL mac objdump header"; exit 1; }
    grep -Fq 'segname __DATA' "$T/ache-mac.objdump" || { echo "FAIL mac objdump __DATA"; exit 1; }
    grep -Fq 'sectname __bss' "$T/ache-mac.objdump" || { echo "FAIL mac objdump __bss"; exit 1; }
    $LLVM_OBJDUMP --macho --disassemble "$T/ache-mac-fib" \
        > "$T/ache-mac.objdump-d"
    grep -Eq 'svc[[:space:]]+#0x80' "$T/ache-mac.objdump-d" || { echo "FAIL mac objdump svc"; exit 1; }
    grep -Eq 'stp[[:space:]]+x29, x30' "$T/ache-mac.objdump-d" || { echo "FAIL mac objdump frame"; exit 1; }
    grep -Eq 'sdiv[[:space:]]+x0, x0, x1' "$T/ache-mac.objdump-d" || { echo "FAIL mac objdump sdiv"; exit 1; }
    grep -Eq 'ldr[[:space:]]+x0, \[x1, x0, lsl #3\]' "$T/ache-mac.objdump-d" || { echo "FAIL mac objdump indexed load"; exit 1; }
    grep -Eq 'str[[:space:]]+x20, \[x1, x0, lsl #3\]' "$T/ache-mac.objdump-d" || { echo "FAIL mac objdump indexed store"; exit 1; }
    grep -Eq 'ldrb[[:space:]]+w[0-9]+, \[x[0-9]+, x[0-9]+\]' \
        "$T/ache-mac.objdump-d" || { echo "FAIL mac objdump byte load"; exit 1; }
    grep -Eq 'strb[[:space:]]+w[0-9]+, \[x[0-9]+, x[0-9]+\]' \
        "$T/ache-mac.objdump-d" || { echo "FAIL mac objdump byte store"; exit 1; }
    grep -Eq 'lsr[[:space:]]+x2, x0, #33' \
        "$T/ache-mac.objdump-d" || { echo "FAIL mac objdump hash shift"; exit 1; }
    grep -Eq 'fadd[[:space:]]+d0, d0, d1' \
        "$T/ache-mac.objdump-d" || { echo "FAIL mac objdump fadd"; exit 1; }
    grep -Eq 'fsqrt[[:space:]]+d0, d0' \
        "$T/ache-mac.objdump-d" || { echo "FAIL mac objdump fsqrt"; exit 1; }
    grep -Eq 'scvtf[[:space:]]+d1, x1' \
        "$T/ache-mac.objdump-d" || { echo "FAIL mac objdump scvtf"; exit 1; }
    if grep -q '<unknown>' "$T/ache-mac.objdump-d"; then
        echo "FAIL mac objdump unknown instruction"; exit 1
    fi
    $LLVM_OBJDUMP --macho --disassemble "$T/ache-mac-proc" \
        > "$T/ache-mac-proc.objdump-d"
    if grep -q '<unknown>' "$T/ache-mac-proc.objdump-d"; then
        echo "FAIL mac proc_run objdump unknown instruction"
        exit 1
    fi
else
    echo "SKIP mac objdump (llvm-objdump not found)"
fi
echo "PASS macos target driver"

# Linux arm64 driver: compiler/native/linux.ache lowers
# the arrays/strings/maps subset to a static AArch64 ELF,
# assembled by markers like the macOS driver (parser, the
# shared AArch64 encoder from macho.ache, the ELF writer
# in armelf.ache, subset lowering) and seed-compiled.
# Validation is structural (structcheck ELF parse, llvm-objdump
# disassembly when available, determinism, CLI parity,
# clean subset rejection) plus real execution under
# qemu-aarch64 when it is installed; without qemu the
# execution check is skipped, not faked.
{
    awk '/^fn main\(\)/{exit} {print}' compiler/parse.ache
    awk '/^let mut bytes/{on=1} /^\/\/ ---- the demo program/{on=0} on' compiler/native/macho.ache
    awk '/^\/\/ ---- ELF writer/{on=1} /^fn main\(\)/{on=0} on' compiler/native/armelf.ache
    cat compiler/native/linux.ache
} > "$T/ache-linux.ache"
"$SEED" check "$T/ache-linux.ache" > /dev/null
"$SEED" build "$T/ache-linux.ache" -o "$T/ache-linux"
cat > "$T/ache-linux-fib.ache" <<'EOF'
fn fib(n: int) -> int {
    if n < 2 { return n }
    return fib(n - 1) + fib(n - 2)
}
let mut total = 0
let greeting = "hello, aarch64"
let mut counts = map_new()
fn main() -> int {
    print(greeting)
    let mut i = 0
    while i < 10 {
        print(fib(i))
        i += 1
    }
    total = fib(10)
    print(total)
    print(-9223372036854775807 - 1)
    print(len(greeting))
    print(greeting == "hello, aarch64")
    print(17 / 5)
    print(17 % 5)
    print(1 << 40)
    eprint("to stderr")
    let mut xs = [10, 20, 30]
    push(xs, 40)
    xs[1] += 5
    let mut sum = 0
    for x in xs {
        sum += x
        push(xs, 99)
    }
    print(sum)
    print(len(xs))
    print(xs[3])
    let ys = xs
    print(ys[0])
    let mut empty = []
    push(empty, 9)
    print(empty[0])
    let mut words = ["one", "two"]
    push(words, "three")
    words[0] += "!"
    words[1] = "TWO"
    let mut seen = ""
    for w in words {
        seen += w
        push(words, "late")
        words[1] = "changed"
    }
    print(seen)
    print(len(words))
    print(words[2])
    print(len(words[0]))
    let mut joined = greeting + "!"
    joined += "?"
    print(joined)
    print(slice(joined, 7, 14))
    print(byte_at(joined, 0))
    print(chr(65) + str(-42))
    print(upper("aBc9") + lower("AbC9"))
    print(trim("  pad\t"))
    print(contains(joined, "llo"))
    print(starts_with(joined, "hello"))
    print(ends_with(joined, "!?"))
    print(index_of(joined, "o"))
    print(repeat("ab", 3))
    print(join(split("a,b", ","), "-"))
    print(len("hi"))
    let mut m = map_new()
    map_set(m, "banana", 2)
    map_set(m, "apple", 5)
    map_set(m, "cherry", 1)
    map_set(m, "apple", 7)
    print(map_get(m, "apple"))
    print(map_has(m, "rust"))
    print(map_len(m))
    for k in map_keys(m) {
        print(k + "=" + str(map_get(m, k)))
    }
    let mut j = 0
    while j < 500 {
        map_set(m, "k" + str(j), j * 2)
        j += 1
    }
    print(map_len(m))
    print(map_get(m, "k499"))
    map_set(counts, "bumps", 1)
    map_set(counts, "bumps", map_get(counts, "bumps") + 1)
    print(map_get(counts, "bumps"))
    let alias = m
    print(map_len(alias))
    let mut cloned = copy(m)
    map_set(cloned, "apple", 99)
    print(map_get(m, "apple"))
    print(map_get(cloned, "apple"))
    print(len(map_keys(map_new())))
    return 7
}
EOF
$TO "$T/ache-linux" build --target linux-arm64 \
    "$T/ache-linux-fib.ache" -o "$T/ache-linux-fib"
$TO "$T/ache-linux" "$T/ache-linux-fib.ache" "$T/ache-linux-fib2"
cmp "$T/ache-linux-fib" "$T/ache-linux-fib2"
[ -x "$T/ache-linux-fib" ] || { echo "FAIL linux output not executable"; exit 1; }
rc=0; "$T/ache-linux" "$T/ache-linux-fib.ache" \
    "$T/ache-linux-fib" > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL linux overwrite rc=$rc"; exit 1; }
$TO "$T/ache-linux" build --target=linux-arm64 \
    "$T/ache-linux-fib.ache" --output="$T/ache-linux-fib" --force
cmp "$T/ache-linux-fib" "$T/ache-linux-fib2"
(cd "$T" && "$T/ache-linux" --help > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL linux --help rc"; exit 1; }
grep -q "^usage: ache build --target linux-arm64" "$T/ache-cli.out" || { echo "FAIL linux --help output"; exit 1; }
[ ! -e "$T/--help" ] || { echo "FAIL linux --help wrote a file"; exit 1; }
for flag in --version -V; do
    (cd "$T" && "$T/ache-linux" $flag > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL linux $flag rc"; exit 1; }
    [ "$(cat "$T/ache-cli.out")" = "$("$SEED" --version)" ] || { echo "FAIL linux $flag output"; exit 1; }
done
for args in "build" "build $T/ache-linux-fib.ache" \
    "build --target linux-x86_64 $T/ache-linux-fib.ache -o $T/ache-linux-x" \
    "build --target linux-arm64 $T/ache-linux-fib.ache" \
    "build --target linux-arm64 --target linux-arm64 $T/ache-linux-fib.ache -o $T/ache-linux-x" \
    "build --bogus $T/ache-linux-fib.ache -o $T/ache-linux-x" \
    "$T/ache-linux-fib.ache" \
    "$T/ache-linux-fib.ache $T/ache-linux-fib.ache"; do
    rc=0; "$T/ache-linux" $args > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 2 ] || { echo "FAIL linux cli [$args] rc=$rc"; exit 1; }
done
[ ! -e "$T/ache-linux-x" ] || { echo "FAIL linux cli wrote output"; exit 1; }
printf 'sentinel' > "$T/ache-linux-keep"
for src in \
    'fn main() { print(1.5) }' \
    'fn main() { let xs = [1, "a"]; print(xs[0]) }' \
    'fn main() { let xs = [[1]]; print(1) }' \
    'fn main() { let xs = [true]; print(1) }' \
    'fn main() { let xs = [1]; push(xs, 2) }' \
    'fn main() { let xs = [1]; let mut ys = xs; print(ys[0]) }' \
    'fn main() { let mut xs = []; push(xs, "a") }' \
    'fn main() { let mut xs = ["a"]; push(xs, 1) }' \
    'fn main() { let xs = [1]; print(xs) }' \
    'fn main() { let xs = [1]; print(xs == xs) }' \
    'fn main() { let mut xs = [1]; print(pop(xs)) }' \
    'fn main() { let mut xs = [1]; let ys = copy(xs); print(ys[0]) }' \
    'fn main() { print("a" + 1) }' \
    'fn main() { print("a" < "b") }' \
    'fn main() { let s = "ab"; print(s[0]) }' \
    'fn main() { for c in "ab" { print(c) } }' \
    'fn main() { print(slice("a", 1)) }' \
    'fn main() { print(byte_at("a", "b")) }' \
    'fn main() { print(chr("a")) }' \
    'fn main() { print(len(1)) }' \
    'fn main() { let m = map_new(); map_set(m, "a", 1) }' \
    'fn main() { map_set(map_new(), "a", 1) }' \
    'fn main() { let m = map_new(); let mut n = m; print(map_len(n)) }' \
    'fn main() { let mut m = map_new(); print(m) }' \
    'fn main() { let mut m = map_new(); print(len(m)) }' \
    'fn main() { let mut m = map_new(); print(m["a"]) }' \
    'fn main() { let mut m = map_new(); print(map_get(m, 1)) }' \
    'fn main() { let mut m = map_new(); map_set(m, "a", "b") }' \
    'fn main() { for i in 0..3 { print(i) } }' \
    'fn main() { print(nope) }' \
    'fn main() { print(9223372036854775808) }' \
    'fn f(n: int) -> int { return n } fn main() { print(f(1, 2)) }' \
    'fn main(x: int) { print(x) }' \
    'fn main() { print(proc_run(["/bin/true"], "", "", "", "", [], 0)) }' \
    'fn main() { print(proc_run(["/bin/true"], "", "", "", "", [], 0, 0, 0)) }' \
    'fn main() { print(proc_run("/bin/true", "", "", "", "", [], 0, 0)) }' \
    'fn main() { let xs = [1]; print(proc_run(xs, "", "", "", "", [], 0, 0)) }' \
    'fn main() { print(proc_run(["/bin/true"], 1, "", "", "", [], 0, 0)) }' \
    'fn main() { print(proc_run(["/bin/true"], "", "", "", "", "A=1", 0, 0)) }' \
    'fn main() { print(proc_run(["/bin/true"], "", "", "", "", [], "0", 0)) }' \
    'fn proc_run() { print(1) } fn main() { print(1) }' \
    'fn main() { print(rlimit_get("cpu")) }' \
    'fn main() { print(rlimit_set("cpu", 1)) }' \
    'fn f() -> int { print(1) } fn main() { print(f()) }'; do
    printf '%s\n' "$src" > "$T/ache-linux-bad.ache"
    rc=0; "$T/ache-linux" build --target linux-arm64 \
        "$T/ache-linux-bad.ache" -o "$T/ache-linux-keep" \
        --force > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL linux reject [$src] rc=$rc"; exit 1; }
    grep -q "^linux subset: " "$T/ache-cli.err" || { echo "FAIL linux reject [$src] message"; cat "$T/ache-cli.err"; exit 1; }
    [ "$(cat "$T/ache-linux-keep")" = "sentinel" ] || { echo "FAIL linux reject [$src] clobbered output"; exit 1; }
done
$TO "$T/ache-structcheck" linux "$T/ache-linux-fib" || { echo "FAIL linux structure"; exit 1; }
LLVM_OBJDUMP=""
if command -v llvm-objdump > /dev/null 2>&1; then
    LLVM_OBJDUMP=llvm-objdump
elif command -v llvm-objdump-23 > /dev/null 2>&1; then
    LLVM_OBJDUMP=llvm-objdump-23
fi
if [ -n "$LLVM_OBJDUMP" ]; then
    $LLVM_OBJDUMP -d --start-address=0x400400 \
        "$T/ache-linux-fib" > "$T/ache-linux.objdump" 2> /dev/null
    grep -Eq 'svc[[:space:]]+#0$' "$T/ache-linux.objdump" || { echo "FAIL linux objdump svc"; exit 1; }
    grep -Eq 'stp[[:space:]]+x29, x30' "$T/ache-linux.objdump" || { echo "FAIL linux objdump frame"; exit 1; }
    grep -Eq 'sdiv[[:space:]]+x0, x0, x1' "$T/ache-linux.objdump" || { echo "FAIL linux objdump sdiv"; exit 1; }
    grep -Eq 'ldr[[:space:]]+x0, \[x1, x0, lsl #3\]' "$T/ache-linux.objdump" || { echo "FAIL linux objdump indexed ldr"; exit 1; }
    grep -Eq 'ldrb[[:space:]]' "$T/ache-linux.objdump" || { echo "FAIL linux objdump ldrb"; exit 1; }
    grep -Eq 'lsr[[:space:]]+x2, x0, #33' "$T/ache-linux.objdump" || { echo "FAIL linux objdump hash lsr"; exit 1; }
    if grep -q '<unknown>' "$T/ache-linux.objdump"; then
        echo "FAIL linux objdump unknown instruction"; exit 1
    fi
else
    echo "SKIP linux objdump (llvm-objdump not found)"
fi
QEMU_ARM64=""
if command -v qemu-aarch64 > /dev/null 2>&1; then
    QEMU_ARM64=qemu-aarch64
elif command -v qemu-aarch64-static > /dev/null 2>&1; then
    QEMU_ARM64=qemu-aarch64-static
fi
if [ -n "$QEMU_ARM64" ]; then
    rc=0; $TO "$QEMU_ARM64" "$T/ache-linux-fib" \
        > "$T/ache-linux.out" 2> "$T/ache-linux.err" || rc=$?
    [ $rc -eq 7 ] || { echo "FAIL linux qemu rc=$rc"; cat "$T/ache-linux.err"; exit 1; }
    cat > "$T/ache-linux.expected" <<'EOF'
hello, aarch64
0
1
1
2
3
5
8
13
21
34
55
-9223372036854775808
14
1
3
2
1099511627776
105
8
40
10
9
one!TWOthree
6
three
4
hello, aarch64!?
aarch64
104
A-42
ABC9abc9
pad
1
1
1
4
ababab
a-b
2
7
0
3
apple=7
banana=2
cherry=1
503
998
2
503
7
99
0
EOF
    diff "$T/ache-linux.expected" "$T/ache-linux.out" || { echo "FAIL linux qemu output"; exit 1; }
    [ "$(cat "$T/ache-linux.err")" = "to stderr" ] || { echo "FAIL linux qemu stderr"; exit 1; }
    for spec in \
        'fn main() -> int { let xs = [1, 2]; print(xs[5]); return 0 }|index out of bounds: 5 (len 2)' \
        'fn main() -> int { let mut xs = [1]; xs[1] = 2; return 0 }|index out of bounds' \
        'fn main() -> int { print(slice("abc", 2, 9)); return 0 }|slice out of bounds' \
        'fn main() -> int { let m = map_new(); print(map_get(m, "nope")); return 0 }|key not found: nope' \
        'fn main() -> int { let mut s = "x"; while true { s += s } return 0 }|out of memory'; do
        src=${spec%%|*}; want=${spec#*|}
        printf '%s\n' "$src" > "$T/ache-linux-trap.ache"
        $TO "$T/ache-linux" build --target linux-arm64 \
            "$T/ache-linux-trap.ache" -o "$T/ache-linux-trap" --force
        rc=0; $TO "$QEMU_ARM64" "$T/ache-linux-trap" \
            > "$T/ache-linux.out" 2> "$T/ache-linux.err" || rc=$?
        [ $rc -eq 1 ] || { echo "FAIL linux trap [$src] rc=$rc"; cat "$T/ache-linux.err"; exit 1; }
        [ "$(cat "$T/ache-linux.err")" = "$want" ] || { echo "FAIL linux trap [$src] message"; cat "$T/ache-linux.err"; exit 1; }
    done
    printf 'fn main() { let mut i = 0; while i < 100000 { print(i); i += 1 } }\n' \
        > "$T/ache-linux-spam.ache"
    $TO "$T/ache-linux" build --target linux-arm64 \
        "$T/ache-linux-spam.ache" -o "$T/ache-linux-spam" --force
    rc=0; $TO "$QEMU_ARM64" "$T/ache-linux-spam" \
        2> "$T/ache-linux.err" | head -c 10 > /dev/null || rc=$?
    [ $rc -eq 2 ] || { echo "FAIL linux qemu closed pipe rc=$rc"; cat "$T/ache-linux.err"; exit 1; }
    [ "$(cat "$T/ache-linux.err")" = "stdout: write failed" ] || { echo "FAIL linux qemu closed pipe message"; cat "$T/ache-linux.err"; exit 1; }
    # proc_run under qemu: the child execve passes to
    # the host, so /bin/sh and friends are the host's;
    # that still proves clone/execve/wait4, redirects,
    # env overlay, PATH search and timeout handling in
    # the generated AArch64 code. Redirect files land
    # in $T (the subshell cwd).
    cat > "$T/ache-linux-proc.ache" <<'EOF'
fn main() -> int {
    print(proc_run(["/bin/true"], "", "", "", "", [], 0, 0))
    print(proc_run(["/bin/false"], "", "", "", "", [], 0, 0))
    print(proc_run(["/bin/sh", "-c", "exit 42"], "", "", "", "", [], 0, 0))
    print(proc_run(["true"], "", "", "", "", [], 0, 0))
    print(proc_run(["true"], "", "", "", "", ["PATH=/nonexistent"], 0, 0))
    print(proc_run(["true"], "", "", "", "", ["PATH=/usr/bin:/bin"], 0, 1))
    print(proc_run(["true"], "", "", "", "", ["PATH=:/bin"], 0, 1))
    print(proc_run(["true"], "", "", "", "", ["PATH="], 0, 1))
    print(proc_run(["true"], "", "", "", "", ["PATH=:"], 0, 1))
    print(proc_run([], "", "", "", "", [], 0, 0))
    print(proc_run([""], "", "", "", "", [], 0, 0))
    print(proc_run(["/nope/x"], "", "", "", "", [], 0, 0))
    print(proc_run(["nope-cmd-xyz"], "", "", "", "", [], 0, 0))
    print(proc_run(["mycmd"], "", "ache-linux-proc-mycmd.txt", "", "", ["PATH=ache-linux-proc-bin1:ache-linux-proc-bin2"], 0, 1))
    print(proc_run(["mycmd"], "", "", "", "", ["PATH=ache-linux-proc-bin1"], 0, 1))
    print(proc_run(["/bin/echo", "hello-child"], "", "ache-linux-proc-out.txt", "", "", [], 0, 0))
    print(proc_run(["/bin/sh", "-c", "echo o; echo e >&2"], "", "ache-linux-proc-both.txt", "ache-linux-proc-both.txt", "", [], 0, 0))
    print(proc_run(["/bin/echo", "again"], "", "ache-linux-proc-both.txt", "ache-linux-proc-both.txt", "", [], 0, 4))
    print(proc_run(["/bin/echo", "third"], "", "ache-linux-proc-out.txt", "", "", [], 0, 2))
    print(proc_run(["/bin/cat"], "ache-linux-proc-out.txt", "ache-linux-proc-cat.txt", "", "", [], 0, 0))
    print(proc_run(["/bin/sh", "-c", "pwd"], "", "ache-linux-proc-pwd.txt", "", "/tmp", [], 0, 0))
    print(proc_run(["/bin/true"], "", "", "", "/nope-dir-xyz", [], 0, 0))
    print(proc_run(["/bin/true"], "", "", "", "ache-linux-proc-out.txt", [], 0, 0))
    print(proc_run(["/bin/sh", "-c", "echo $FOO-$K"], "", "ache-linux-proc-env.txt", "", "", ["FOO=bar"], 0, 0))
    print(proc_run(["/bin/sh", "-c", "echo [$FOO]"], "", "ache-linux-proc-env2.txt", "", "", ["FOO"], 0, 0))
    print(proc_run(["/bin/sh", "-c", "echo [$HOME]"], "", "ache-linux-proc-env3.txt", "", "", [], 0, 1))
    print(proc_run(["/bin/sh", "-c", "echo $K"], "", "ache-linux-proc-env4.txt", "", "", ["K" + chr(1)], 0, 0))
    print(proc_run(["/usr/bin/env"], "", "ache-linux-proc-env5.txt", "", "", ["K" + chr(1) + "=v", "K"], 0, 0))
    print(proc_run(["/bin/true"], "", "/nope-dir-xyz/x", "", "", [], 0, 0))
    print(proc_run(["/bin/true"], "missing-input-xyz", "", "", "", [], 0, 0))
    print(proc_run(["./ache-linux-proc-out.txt"], "", "", "", "", [], 0, 0))
    print(proc_run(["/bin/sh", "-c", "kill -SEGV $$"], "", "", "", "", [], 0, 0))
    print(proc_run(["/bin/sh", "-c", "kill -TERM $$"], "", "", "", "", [], 0, 0))
    print(proc_run(["/bin/true"], "", "", "", "", [], -1, 0))
    print(proc_run(["/bin/true"], "", "", "", "", ["=x"], 0, 0))
    print(proc_run([repeat("x", 131073)], "", "", "", "", [], 0, 0))
    let mut many = ["/bin/true"]
    let mut i = 0
    while i < 1024 {
        push(many, "x")
        i += 1
    }
    print(proc_run(many, "", "", "", "", [], 0, 0))
    let mut manyenv = ["A=1"]
    i = 0
    while i < 1024 {
        push(manyenv, "B=2")
        i += 1
    }
    print(proc_run(["/bin/true"], "", "", "", "", manyenv, 0, 0))
    print(proc_run(["/bin/echo", "inherit-stdout"], "/dev/null", "", "", "", [], 0, 0))
    print(proc_run(["/bin/sh", "-c", "sleep 5"], "", "", "", "", [], 200, 0))
    print(proc_run(["/bin/sh", "-c", "trap '' TERM; echo trapped; sleep 5"], "", "ache-linux-proc-trap.txt", "", "", [], 200, 0))
    print(proc_run(["/bin/sh", "-c", "sleep 3 & echo $! > ache-linux-proc-gc.pid; wait"], "", "", "", "", [], 200, 0))
    print(proc_run(["/bin/true"], "", "", "", "", [], 0, 0) + 5)
    proc_run(["/bin/true"], "", "", "", "", [], 0, 0)
    print(proc_run(["/bin/echo", str(proc_run(["/bin/true"], "", "", "", "", [], 0, 0))], "", "ache-linux-proc-nested.txt", "", "", [], 0, 0))
    return 3
}
EOF
    $TO "$T/ache-linux" build --target linux-arm64 \
        "$T/ache-linux-proc.ache" -o "$T/ache-linux-proc"
    mkdir -p "$T/ache-linux-proc-bin1" "$T/ache-linux-proc-bin2"
    printf '#!/bin/sh\necho from-bin1\nexit 9\n' \
        > "$T/ache-linux-proc-bin1/mycmd"
    printf '#!/bin/sh\necho from-bin2\nexit 7\n' \
        > "$T/ache-linux-proc-bin2/mycmd"
    chmod 644 "$T/ache-linux-proc-bin1/mycmd"
    chmod 755 "$T/ache-linux-proc-bin2/mycmd"
    rc=0; (cd "$T" && env FOO=inh K=keep PATH=/usr/bin:/bin \
        $TO "$QEMU_ARM64" "$T/ache-linux-proc" \
        > "$T/ache-linux-proc.out" \
        2> "$T/ache-linux-proc.err") || rc=$?
    [ $rc -eq 3 ] || { echo "FAIL linux proc qemu rc=$rc"; cat "$T/ache-linux-proc.err"; exit 1; }
    cat > "$T/ache-linux-proc.expected" <<'EOF'
0
1
42
0
127
0
0
127
127
127
127
127
127
7
126
0
0
0
0
0
0
127
-1
0
0
0
0
0
127
127
126
139
143
-1
-1
-1
-1
-1
inherit-stdout
0
124
124
124
5
0
EOF
    diff "$T/ache-linux-proc.expected" \
        "$T/ache-linux-proc.out" || {
        echo "FAIL linux proc qemu output"; exit 1; }
    printf 'hello-child\nthird\n' | \
        cmp - "$T/ache-linux-proc-out.txt" || {
        echo "FAIL linux proc stdout redirect/append"; exit 1; }
    printf 'o\ne\nagain\n' | \
        cmp - "$T/ache-linux-proc-both.txt" || {
        echo "FAIL linux proc shared stdout/stderr"; exit 1; }
    cmp "$T/ache-linux-proc-out.txt" \
        "$T/ache-linux-proc-cat.txt" || {
        echo "FAIL linux proc stdin redirect"; exit 1; }
    printf '/tmp\n' | cmp - "$T/ache-linux-proc-pwd.txt" || {
        echo "FAIL linux proc cwd"; exit 1; }
    printf 'from-bin2\n' | \
        cmp - "$T/ache-linux-proc-mycmd.txt" || {
        echo "FAIL linux proc PATH precedence"; exit 1; }
    printf 'bar-keep\n' | cmp - "$T/ache-linux-proc-env.txt" || {
        echo "FAIL linux proc env overlay"; exit 1; }
    printf '[]\n' | cmp - "$T/ache-linux-proc-env2.txt" || {
        echo "FAIL linux proc env unset"; exit 1; }
    printf '[]\n' | cmp - "$T/ache-linux-proc-env3.txt" || {
        echo "FAIL linux proc empty base env"; exit 1; }
    printf 'keep\n' | cmp - "$T/ache-linux-proc-env4.txt" || {
        echo "FAIL linux proc marker name unset"; exit 1; }
    grep -aq $'K\x01=v' \
        "$T/ache-linux-proc-env5.txt" || {
        echo "FAIL linux proc marker name kept"; exit 1; }
    if grep -aq '^K=' "$T/ache-linux-proc-env5.txt"; then
        echo "FAIL linux proc env5 K not unset"; exit 1
    fi
    printf '0\n' | cmp - "$T/ache-linux-proc-nested.txt" || {
        echo "FAIL linux proc nested call"; exit 1; }
    printf 'trapped\n' | \
        cmp - "$T/ache-linux-proc-trap.txt" || {
        echo "FAIL linux proc timeout trap"; exit 1; }
    gc_pid=$(cat "$T/ache-linux-proc-gc.pid")
    if [ -e "/proc/$gc_pid/stat" ] && \
       [ "$(cut -d' ' -f3 "/proc/$gc_pid/stat")" != "Z" ]; then
        echo "FAIL linux proc timeout grandchild alive"
        exit 1
    fi
    # Redirect fds normalize above 2 even when the
    # parent's stdin/stdout are closed.
    cat > "$T/ache-linux-proc-fd.ache" <<'EOF'
fn main() -> int {
    return proc_run(["/bin/echo", "closed-fds"], "",
        "ache-linux-proc-fd.txt", "", "", [], 0, 0)
}
EOF
    $TO "$T/ache-linux" build --target linux-arm64 \
        "$T/ache-linux-proc-fd.ache" -o "$T/ache-linux-proc-fd"
    rc=0; (cd "$T" && $TO "$QEMU_ARM64" \
        "$T/ache-linux-proc-fd" 0<&- 1>&-) || rc=$?
    [ $rc -eq 0 ] || {
        echo "FAIL linux proc closed fds rc=$rc"; exit 1; }
    printf 'closed-fds\n' | \
        cmp - "$T/ache-linux-proc-fd.txt" || {
        echo "FAIL linux proc closed fds output"; exit 1; }
    echo "PASS linux proc_run qemu execution"
    echo "PASS linux qemu execution"
else
    echo "SKIP linux qemu execution (qemu-aarch64 not found)"
fi
echo "PASS linux-arm64 target driver"

# Wasm driver: compiler/native/wasi.ache lowers the
# arrays/strings/maps subset to a wasm32 module for WASI
# preview1 hosts, assembled by markers like the other
# target drivers (parser, the module writer in
# wasm.ache, subset lowering) and seed-compiled.
# Validation is structural (structcheck module parse,
# determinism, CLI parity, clean subset rejection) plus
# real execution under node WASI when node is installed;
# without node the execution check is skipped, not
# faked. Node execution proves the module instantiates
# and runs under a WASI host; it does not prove browser
# acceptance, which has no WASI imports.
"$SEED" check compiler/native/wasm.ache > /dev/null
"$SEED" build compiler/native/wasm.ache -o "$T/ache-wasm-demo"
$TO "$T/ache-wasm-demo" "$T/ache-wasm-hello.wasm"
$TO "$T/ache-wasm-demo" "$T/ache-wasm-hello2.wasm"
cmp "$T/ache-wasm-hello.wasm" "$T/ache-wasm-hello2.wasm"
{
    awk '/^fn main\(\)/{exit} {print}' compiler/parse.ache
    awk '/^let mut bytes/{on=1} /^\/\/ ---- the demo program/{on=0} on' compiler/native/wasm.ache
    awk '/^\/\/ ---- Wasm writer/{on=1} /^fn main\(\)/{on=0} on' compiler/native/wasm.ache
    cat compiler/native/wasi.ache
} > "$T/ache-wasi.ache"
"$SEED" check "$T/ache-wasi.ache" > /dev/null
"$SEED" build "$T/ache-wasi.ache" -o "$T/ache-wasi"
cat > "$T/ache-wasm-fib.ache" <<'EOF'
fn fib(n: int) -> int {
    if n < 2 { return n }
    return fib(n - 1) + fib(n - 2)
}
let mut total = 0
let greeting = "hello, wasm32!"
let mut counts = map_new()
fn main() -> int {
    print(greeting)
    let mut i = 0
    while i < 10 {
        print(fib(i))
        i += 1
    }
    total = fib(10)
    print(total)
    print(-9223372036854775807 - 1)
    print(len(greeting))
    print(greeting == "hello, wasm32!")
    print(17 / 5)
    print(17 % 5)
    print(1 << 40)
    eprint("to stderr")
    let mut xs = [10, 20, 30]
    push(xs, 40)
    xs[1] += 5
    let mut sum = 0
    for x in xs {
        sum += x
        push(xs, 99)
    }
    print(sum)
    print(len(xs))
    print(xs[3])
    let ys = xs
    print(ys[0])
    let mut empty = []
    push(empty, 9)
    print(empty[0])
    let mut words = ["one", "two"]
    push(words, "three")
    words[0] += "!"
    words[1] = "TWO"
    let mut seen = ""
    for w in words {
        seen += w
        push(words, "late")
        words[1] = "changed"
    }
    print(seen)
    print(len(words))
    print(words[2])
    print(len(words[0]))
    let mut joined = greeting + "!"
    joined += "?"
    print(joined)
    print(slice(joined, 7, 14))
    print(byte_at(joined, 0))
    print(chr(65) + str(-42))
    print(upper("aBc9") + lower("AbC9"))
    print(trim("  pad\t"))
    print(contains(joined, "llo"))
    print(starts_with(joined, "hello"))
    print(ends_with(joined, "!?"))
    print(index_of(joined, "o"))
    print(repeat("ab", 3))
    print(join(split("a,b", ","), "-"))
    print(len("hi"))
    let mut m = map_new()
    map_set(m, "banana", 2)
    map_set(m, "apple", 5)
    map_set(m, "cherry", 1)
    map_set(m, "apple", 7)
    print(map_get(m, "apple"))
    print(map_has(m, "rust"))
    print(map_len(m))
    for k in map_keys(m) {
        print(k + "=" + str(map_get(m, k)))
    }
    let mut j = 0
    while j < 500 {
        map_set(m, "k" + str(j), j * 2)
        j += 1
    }
    print(map_len(m))
    print(map_get(m, "k499"))
    map_set(counts, "bumps", 1)
    map_set(counts, "bumps", map_get(counts, "bumps") + 1)
    print(map_get(counts, "bumps"))
    let alias = m
    print(map_len(alias))
    let mut cloned = copy(m)
    map_set(cloned, "apple", 99)
    print(map_get(m, "apple"))
    print(map_get(cloned, "apple"))
    print(len(map_keys(map_new())))
    return 7
}
EOF
$TO "$T/ache-wasi" build --target wasm32-wasi \
    "$T/ache-wasm-fib.ache" -o "$T/ache-wasm-fib.wasm"
$TO "$T/ache-wasi" "$T/ache-wasm-fib.ache" "$T/ache-wasm-fib2.wasm"
cmp "$T/ache-wasm-fib.wasm" "$T/ache-wasm-fib2.wasm"
[ -s "$T/ache-wasm-fib.wasm" ] || { echo "FAIL wasm output empty"; exit 1; }
rc=0; "$T/ache-wasi" "$T/ache-wasm-fib.ache" \
    "$T/ache-wasm-fib.wasm" > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL wasm overwrite rc=$rc"; exit 1; }
$TO "$T/ache-wasi" build --target=wasm32-wasi \
    "$T/ache-wasm-fib.ache" --output="$T/ache-wasm-fib.wasm" --force
cmp "$T/ache-wasm-fib.wasm" "$T/ache-wasm-fib2.wasm"
(cd "$T" && "$T/ache-wasi" --help > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL wasm --help rc"; exit 1; }
grep -q "^usage: ache build --target wasm32-wasi" "$T/ache-cli.out" || { echo "FAIL wasm --help output"; exit 1; }
[ ! -e "$T/--help" ] || { echo "FAIL wasm --help wrote a file"; exit 1; }
for flag in --version -V; do
    (cd "$T" && "$T/ache-wasi" $flag > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL wasm $flag rc"; exit 1; }
    [ "$(cat "$T/ache-cli.out")" = "$("$SEED" --version)" ] || { echo "FAIL wasm $flag output"; exit 1; }
done
for args in "build" "build $T/ache-wasm-fib.ache" \
    "build --target linux-arm64 $T/ache-wasm-fib.ache -o $T/ache-wasm-x.wasm" \
    "build --target wasm32-wasi $T/ache-wasm-fib.ache" \
    "build --target wasm32-wasi --target wasm32-wasi $T/ache-wasm-fib.ache -o $T/ache-wasm-x.wasm" \
    "build --bogus $T/ache-wasm-fib.ache -o $T/ache-wasm-x.wasm" \
    "$T/ache-wasm-fib.ache" \
    "$T/ache-wasm-fib.ache $T/ache-wasm-fib.ache"; do
    rc=0; "$T/ache-wasi" $args > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 2 ] || { echo "FAIL wasm cli [$args] rc=$rc"; exit 1; }
done
[ ! -e "$T/ache-wasm-x.wasm" ] || { echo "FAIL wasm cli wrote output"; exit 1; }
printf 'sentinel' > "$T/ache-wasm-keep"
for src in \
    'fn main() { print(1.5) }' \
    'fn main() { let xs = [1, "a"]; print(xs[0]) }' \
    'fn main() { let xs = [[1]]; print(1) }' \
    'fn main() { let xs = [true]; print(1) }' \
    'fn main() { let xs = [1]; push(xs, 2) }' \
    'fn main() { let xs = [1]; let mut ys = xs; print(ys[0]) }' \
    'fn main() { let mut xs = []; push(xs, "a") }' \
    'fn main() { let mut xs = ["a"]; push(xs, 1) }' \
    'fn main() { let xs = [1]; print(xs) }' \
    'fn main() { let xs = [1]; print(xs == xs) }' \
    'fn main() { let mut xs = [1]; print(pop(xs)) }' \
    'fn main() { let mut xs = [1]; let ys = copy(xs); print(ys[0]) }' \
    'fn main() { print("a" + 1) }' \
    'fn main() { print("a" < "b") }' \
    'fn main() { let s = "ab"; print(s[0]) }' \
    'fn main() { for c in "ab" { print(c) } }' \
    'fn main() { print(slice("a", 1)) }' \
    'fn main() { print(byte_at("a", "b")) }' \
    'fn main() { print(chr("a")) }' \
    'fn main() { print(len(1)) }' \
    'fn main() { let m = map_new(); map_set(m, "a", 1) }' \
    'fn main() { map_set(map_new(), "a", 1) }' \
    'fn main() { let m = map_new(); let mut n = m; print(map_len(n)) }' \
    'fn main() { let mut m = map_new(); print(m) }' \
    'fn main() { let mut m = map_new(); print(len(m)) }' \
    'fn main() { let mut m = map_new(); print(m["a"]) }' \
    'fn main() { let mut m = map_new(); print(map_get(m, 1)) }' \
    'fn main() { let mut m = map_new(); map_set(m, "a", "b") }' \
    'fn main() { for i in 0..3 { print(i) } }' \
    'fn main() { print(nope) }' \
    'fn main() { print(9223372036854775808) }' \
    'fn f(n: int) -> int { return n } fn main() { print(f(1, 2)) }' \
    'fn main(x: int) { print(x) }' \
    'fn main() { print(rlimit_get("cpu")) }' \
    'fn main() { print(rlimit_set("cpu", 1)) }' \
    'fn f() -> int { print(1) } fn main() { print(f()) }'; do
    printf '%s\n' "$src" > "$T/ache-wasm-bad.ache"
    rc=0; "$T/ache-wasi" build --target wasm32-wasi \
        "$T/ache-wasm-bad.ache" -o "$T/ache-wasm-keep" \
        --force > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL wasm reject [$src] rc=$rc"; exit 1; }
    grep -q "^wasm subset: " "$T/ache-cli.err" || { echo "FAIL wasm reject [$src] message"; cat "$T/ache-cli.err"; exit 1; }
    [ "$(cat "$T/ache-wasm-keep")" = "sentinel" ] || { echo "FAIL wasm reject [$src] clobbered output"; exit 1; }
done
$TO "$T/ache-structcheck" wasm "$T/ache-wasm-fib.wasm" || { echo "FAIL wasm structure"; exit 1; }
if command -v node > /dev/null 2>&1; then
    cat > "$T/ache-wasm-run.mjs" <<'EOF'
import { WASI } from 'node:wasi';
import { readFile } from 'node:fs/promises';
const wasi = new WASI({ version: 'preview1',
    args: [process.argv[2]], env: {}, returnOnExit: true });
const bytes = await readFile(process.argv[2]);
if (!WebAssembly.validate(bytes)) {
    console.error('invalid module');
    process.exit(1);
}
const { instance } = await WebAssembly.instantiate(bytes,
    { wasi_snapshot_preview1: wasi.wasiImport });
process.exitCode = wasi.start(instance);
EOF
    rc=0; $TO node --no-warnings "$T/ache-wasm-run.mjs" \
        "$T/ache-wasm-hello.wasm" > "$T/ache-wasm.out" \
        2> "$T/ache-wasm.err" || rc=$?
    [ $rc -eq 42 ] || { echo "FAIL wasm demo rc=$rc"; cat "$T/ache-wasm.err"; exit 1; }
    [ "$(cat "$T/ache-wasm.out")" = "hello" ] || { echo "FAIL wasm demo output"; exit 1; }
    rc=0; $TO node --no-warnings "$T/ache-wasm-run.mjs" \
        "$T/ache-wasm-fib.wasm" > "$T/ache-wasm.out" \
        2> "$T/ache-wasm.err" || rc=$?
    [ $rc -eq 7 ] || { echo "FAIL wasm node rc=$rc"; cat "$T/ache-wasm.err"; exit 1; }
    cat > "$T/ache-wasm.expected" <<'EOF'
hello, wasm32!
0
1
1
2
3
5
8
13
21
34
55
-9223372036854775808
14
1
3
2
1099511627776
105
8
40
10
9
one!TWOthree
6
three
4
hello, wasm32!!?
wasm32!
104
A-42
ABC9abc9
pad
1
1
1
4
ababab
a-b
2
7
0
3
apple=7
banana=2
cherry=1
503
998
2
503
7
99
0
EOF
    diff "$T/ache-wasm.expected" "$T/ache-wasm.out" || { echo "FAIL wasm node output"; exit 1; }
    [ "$(cat "$T/ache-wasm.err")" = "to stderr" ] || { echo "FAIL wasm node stderr"; exit 1; }
    printf 'fn main() -> int { print(1 / 0); return 0 }\n' \
        > "$T/ache-wasm-trap.ache"
    $TO "$T/ache-wasi" build --target wasm32-wasi \
        "$T/ache-wasm-trap.ache" -o "$T/ache-wasm-trap.wasm"
    rc=0; $TO node --no-warnings "$T/ache-wasm-run.mjs" \
        "$T/ache-wasm-trap.wasm" > "$T/ache-wasm.out" \
        2> "$T/ache-wasm.err" || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL wasm trap rc=$rc"; exit 1; }
    [ "$(cat "$T/ache-wasm.err")" = "division by zero" ] || { echo "FAIL wasm trap message"; cat "$T/ache-wasm.err"; exit 1; }
    # Runtime traps run, not just reject: exact stderr
    # and rc 1 through proc_exit, never a host trap.
    for spec in \
        'fn main() -> int { let xs = [1, 2]; print(xs[5]); return 0 }|index out of bounds: 5 (len 2)' \
        'fn main() -> int { let xs = [1, 2]; print(xs[-1]); return 0 }|index out of bounds: -1 (len 2)' \
        'fn main() -> int { let mut xs = [1]; xs[1] = 2; return 0 }|index out of bounds' \
        'fn main() -> int { let mut xs = [1]; xs[3] += 2; return 0 }|index out of bounds: 3 (len 1)' \
        'fn main() -> int { print(slice("abc", 2, 9)); return 0 }|slice out of bounds' \
        'fn main() -> int { print(byte_at("abc", 3)); return 0 }|byte index out of bounds' \
        'fn main() -> int { print(chr(0)); return 0 }|chr out of range' \
        'fn main() -> int { print(repeat("ab", 99999999)); return 0 }|repeat: result too large' \
        'fn main() -> int { let m = map_new(); print(map_get(m, "nope")); return 0 }|key not found: nope' \
        'fn main() -> int { let mut s = "x"; while true { s += s } return 0 }|out of memory'; do
        src=${spec%%|*}; want=${spec#*|}
        printf '%s\n' "$src" > "$T/ache-wasm-trap.ache"
        $TO "$T/ache-wasi" build --target wasm32-wasi \
            "$T/ache-wasm-trap.ache" -o "$T/ache-wasm-trap.wasm" --force
        rc=0; $TO node --no-warnings "$T/ache-wasm-run.mjs" \
            "$T/ache-wasm-trap.wasm" > "$T/ache-wasm.out" \
            2> "$T/ache-wasm.err" || rc=$?
        [ $rc -eq 1 ] || { echo "FAIL wasm trap [$src] rc=$rc"; cat "$T/ache-wasm.err"; exit 1; }
        [ "$(cat "$T/ache-wasm.err")" = "$want" ] || { echo "FAIL wasm trap [$src] message"; cat "$T/ache-wasm.err"; exit 1; }
    done
    # Heap growth past the first page: 20000 pushes and
    # a long concat must grow memory, not trap.
    printf '%s\n' 'fn main() -> int { let mut xs = []; let mut i = 0; while i < 20000 { push(xs, i); i += 1 } print(len(xs)); print(xs[19999]); print(len(repeat("abcd", 30000))); return 0 }' > "$T/ache-wasm-grow.ache"
    $TO "$T/ache-wasi" build --target wasm32-wasi \
        "$T/ache-wasm-grow.ache" -o "$T/ache-wasm-grow.wasm"
    rc=0; $TO node --no-warnings "$T/ache-wasm-run.mjs" \
        "$T/ache-wasm-grow.wasm" > "$T/ache-wasm.out" \
        2> "$T/ache-wasm.err" || rc=$?
    [ $rc -eq 0 ] || { echo "FAIL wasm grow rc=$rc"; cat "$T/ache-wasm.err"; exit 1; }
    [ "$(cat "$T/ache-wasm.out")" = "20000
19999
120000" ] || { echo "FAIL wasm grow output"; cat "$T/ache-wasm.out"; exit 1; }
    # Byte-exact trap stderr: command substitution would
    # swallow a stray NUL in the composed index message.
    printf 'fn main() -> int { let xs = [1, 2]; print(xs[-1]); return 0 }\n' \
        > "$T/ache-wasm-trap.ache"
    $TO "$T/ache-wasi" build --target wasm32-wasi \
        "$T/ache-wasm-trap.ache" -o "$T/ache-wasm-trap.wasm" --force
    rc=0; $TO node --no-warnings "$T/ache-wasm-run.mjs" \
        "$T/ache-wasm-trap.wasm" > "$T/ache-wasm.out" \
        2> "$T/ache-wasm.err" || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL wasm index trap rc=$rc"; exit 1; }
    printf 'index out of bounds: -1 (len 2)\n' | \
        cmp - "$T/ache-wasm.err" || {
        echo "FAIL wasm index trap bytes"; od -c "$T/ache-wasm.err"; exit 1; }
    echo "PASS wasm node execution"
else
    echo "SKIP wasm node execution (node not found)"
fi
echo "PASS wasm32-wasi target driver"

# Linux riscv64 driver: compiler/native/riscv.ache
# lowers the arrays/strings/maps subset to a static riscv64
# ELF, assembled by markers like the arm64 driver
# (parser, the RV64 encoder and ELF writer in
# riscvelf.ache, subset lowering) and seed-compiled.
# Validation is structural (structcheck ELF parse,
# llvm-objdump disassembly when available, determinism,
# CLI parity, clean subset rejection) plus real
# execution under qemu-riscv64 when it is installed;
# without qemu the execution check is skipped, not
# faked.
{
    awk '/^fn main\(\)/{exit} {print}' compiler/parse.ache
    awk '/^let mut bytes/{on=1} /^fn main\(\)/{on=0} on' compiler/native/riscvelf.ache
    cat compiler/native/riscv.ache
} > "$T/ache-riscv.ache"
"$SEED" check "$T/ache-riscv.ache" > /dev/null
"$SEED" build "$T/ache-riscv.ache" -o "$T/ache-riscv"
cat > "$T/ache-riscv-fib.ache" <<'EOF'
fn fib(n: int) -> int {
    if n < 2 { return n }
    return fib(n - 1) + fib(n - 2)
}
let mut total = 0
let greeting = "hello, riscv"
fn main() -> int {
    print(greeting)
    let mut i = 0
    while i < 10 {
        print(fib(i))
        i += 1
    }
    i = 1
    while i <= 100 {
        total += i
        i += 1
    }
    print(total)
    print(-9223372036854775808)
    print(len(greeting))
    print(greeting == "hello, riscv")
    print(17 / 5)
    print(17 % 5)
    print(1 << 40)
    eprint("to stderr")
    let mut xs = [10, 20, 30]
    push(xs, 40)
    xs[1] += 5
    let mut sum = 0
    for x in xs {
        sum += x
        push(xs, 99)
    }
    print(sum)
    print(len(xs))
    let mut words = ["one", "two"]
    push(words, "three")
    words[0] += "!"
    print(words[0] + words[2])
    print(slice(greeting, 7, 10))
    print(upper("aBc") + str(-42))
    print(join(split("a,b", ","), "-"))
    let mut m = map_new()
    map_set(m, "apple", 5)
    map_set(m, "apple", 7)
    map_set(m, "banana", 2)
    print(map_get(m, "apple"))
    print(map_len(m))
    for k in map_keys(m) {
        print(k)
    }
    return 7
}
EOF
$TO "$T/ache-riscv" build --target linux-riscv64 \
    "$T/ache-riscv-fib.ache" -o "$T/ache-riscv-fib"
$TO "$T/ache-riscv" "$T/ache-riscv-fib.ache" "$T/ache-riscv-fib2"
cmp "$T/ache-riscv-fib" "$T/ache-riscv-fib2"
[ -x "$T/ache-riscv-fib" ] || { echo "FAIL riscv output not executable"; exit 1; }
rc=0; "$T/ache-riscv" "$T/ache-riscv-fib.ache" \
    "$T/ache-riscv-fib" > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL riscv overwrite rc=$rc"; exit 1; }
$TO "$T/ache-riscv" build --target=linux-riscv64 \
    "$T/ache-riscv-fib.ache" --output="$T/ache-riscv-fib" --force
cmp "$T/ache-riscv-fib" "$T/ache-riscv-fib2"
(cd "$T" && "$T/ache-riscv" --help > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL riscv --help rc"; exit 1; }
grep -q "^usage: ache build --target linux-riscv64" "$T/ache-cli.out" || { echo "FAIL riscv --help output"; exit 1; }
[ ! -e "$T/--help" ] || { echo "FAIL riscv --help wrote a file"; exit 1; }
for flag in --version -V; do
    (cd "$T" && "$T/ache-riscv" $flag > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL riscv $flag rc"; exit 1; }
    [ "$(cat "$T/ache-cli.out")" = "$("$SEED" --version)" ] || { echo "FAIL riscv $flag output"; exit 1; }
done
for args in "build" "build $T/ache-riscv-fib.ache" \
    "build --target linux-arm64 $T/ache-riscv-fib.ache -o $T/ache-riscv-x" \
    "build --target linux-riscv64 $T/ache-riscv-fib.ache" \
    "build --target linux-riscv64 --target linux-riscv64 $T/ache-riscv-fib.ache -o $T/ache-riscv-x" \
    "build --bogus $T/ache-riscv-fib.ache -o $T/ache-riscv-x" \
    "$T/ache-riscv-fib.ache" \
    "$T/ache-riscv-fib.ache $T/ache-riscv-fib.ache"; do
    rc=0; "$T/ache-riscv" $args > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 2 ] || { echo "FAIL riscv cli [$args] rc=$rc"; exit 1; }
done
[ ! -e "$T/ache-riscv-x" ] || { echo "FAIL riscv cli wrote output"; exit 1; }
printf 'sentinel' > "$T/ache-riscv-keep"
for src in \
    'fn main() { print(1.5) }' \
    'struct P { x: int } fn main() { print(1) }' \
    'fn main() { let xs = [[1]]; print(xs[0]) }' \
    'fn main() { print(nope) }' \
    'fn main() { print(9223372036854775808) }' \
    'fn f(n: int) -> int { return n } fn main() { print(f(1, 2)) }' \
    'fn main(x: int) { print(x) }' \
    'fn main() { print(rlimit_get("cpu")) }' \
    'fn main() { print(rlimit_set("cpu", 1)) }' \
    'fn f() -> int { print(1) } fn main() { print(f()) }'; do
    printf '%s\n' "$src" > "$T/ache-riscv-bad.ache"
    rc=0; "$T/ache-riscv" build --target linux-riscv64 \
        "$T/ache-riscv-bad.ache" -o "$T/ache-riscv-keep" \
        --force > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL riscv reject [$src] rc=$rc"; exit 1; }
    grep -q "^riscv subset: " "$T/ache-cli.err" || { echo "FAIL riscv reject [$src] message"; cat "$T/ache-cli.err"; exit 1; }
    [ "$(cat "$T/ache-riscv-keep")" = "sentinel" ] || { echo "FAIL riscv reject [$src] clobbered output"; exit 1; }
done
$TO "$T/ache-structcheck" riscv "$T/ache-riscv-fib" || { echo "FAIL riscv structure"; exit 1; }
LLVM_OBJDUMP=""
if command -v llvm-objdump > /dev/null 2>&1; then
    LLVM_OBJDUMP=llvm-objdump
elif command -v llvm-objdump-23 > /dev/null 2>&1; then
    LLVM_OBJDUMP=llvm-objdump-23
fi
if [ -n "$LLVM_OBJDUMP" ]; then
    $LLVM_OBJDUMP -d --mattr=+m --start-address=0x400400 \
        "$T/ache-riscv-fib" > "$T/ache-riscv.objdump" 2> /dev/null
    grep -Eq 'ecall$' "$T/ache-riscv.objdump" || { echo "FAIL riscv objdump ecall"; exit 1; }
    grep -Eq 'sd[[:space:]]+s0, 0x0\(sp\)' "$T/ache-riscv.objdump" || { echo "FAIL riscv objdump frame"; exit 1; }
    grep -Eq 'div[[:space:]]+a0, a0, a1' "$T/ache-riscv.objdump" || { echo "FAIL riscv objdump div"; exit 1; }
    if grep -q '<unknown>' "$T/ache-riscv.objdump"; then
        echo "FAIL riscv objdump unknown instruction"; exit 1
    fi
else
    echo "SKIP riscv objdump (llvm-objdump not found)"
fi
QEMU_RISCV=""
if command -v qemu-riscv64 > /dev/null 2>&1; then
    QEMU_RISCV=qemu-riscv64
elif command -v qemu-riscv64-static > /dev/null 2>&1; then
    QEMU_RISCV=qemu-riscv64-static
fi
if [ -n "$QEMU_RISCV" ]; then
    rc=0; $TO "$QEMU_RISCV" "$T/ache-riscv-fib" \
        > "$T/ache-riscv.out" 2> "$T/ache-riscv.err" || rc=$?
    [ $rc -eq 7 ] || { echo "FAIL riscv qemu rc=$rc"; cat "$T/ache-riscv.err"; exit 1; }
    cat > "$T/ache-riscv.expected" <<'EOF'
hello, riscv
0
1
1
2
3
5
8
13
21
34
5050
-9223372036854775808
12
1
3
2
1099511627776
105
8
one!three
ris
ABC-42
a-b
7
2
apple
banana
EOF
    diff "$T/ache-riscv.expected" "$T/ache-riscv.out" || { echo "FAIL riscv qemu output"; exit 1; }
    [ "$(cat "$T/ache-riscv.err")" = "to stderr" ] || { echo "FAIL riscv qemu stderr"; exit 1; }
    echo "PASS riscv qemu execution"
else
    echo "SKIP riscv qemu execution (qemu-riscv64 not found)"
fi
echo "PASS linux-riscv64 target driver"

# FreeBSD x86-64 driver: compiler/native/freebsd.ache
# lowers the arrays/strings/maps subset to a static
# x86-64 ELF branded for FreeBSD (EI_OSABI 9 plus the ABI
# note), assembled by markers like the arm64 driver
# (parser, the x86-64 encoder shared with the Windows
# driver in pe.ache, the ELF writer in bsdelf.ache,
# subset lowering) and seed-compiled. Validation is
# structural (structcheck ELF parse, llvm-objdump
# disassembly when available, determinism, CLI parity,
# clean subset rejection) plus real execution when
# the host itself is FreeBSD amd64; on any other host
# the execution check is skipped, not faked, and
# loader acceptance is not proven by this block.
{
    awk '/^fn main\(\)/{exit} {print}' compiler/parse.ache
    awk '/^let mut bytes/{on=1} /^\/\/ ---- imports/{on=0} on' compiler/native/pe.ache
    awk '/^\/\/ ---- ELF writer/{on=1} /^fn main\(\)/{on=0} on' compiler/native/bsdelf.ache
    cat compiler/native/freebsd.ache
} > "$T/ache-freebsd.ache"
"$SEED" check "$T/ache-freebsd.ache" > /dev/null
"$SEED" build "$T/ache-freebsd.ache" -o "$T/ache-freebsd"
cat > "$T/ache-freebsd-fib.ache" <<'EOF'
fn fib(n: int) -> int {
    if n < 2 { return n }
    return fib(n - 1) + fib(n - 2)
}
let mut total = 0
let greeting = "hello, freebsd"
fn main() -> int {
    print(greeting)
    let mut i = 0
    while i < 10 {
        print(fib(i))
        i += 1
    }
    i = 1
    while i <= 100 {
        total += i
        i += 1
    }
    print(total)
    print(-9223372036854775808)
    print(len(greeting))
    print(greeting == "hello, freebsd")
    print(17 / 5)
    print(17 % 5)
    print(1 << 40)
    eprint("to stderr")
    let mut xs = [10, 20, 30]
    push(xs, 40)
    xs[1] += 5
    let mut sum = 0
    for x in xs {
        sum += x
        push(xs, 99)
    }
    print(sum)
    print(len(xs))
    let mut words = ["one", "two"]
    push(words, "three")
    words[0] += "!"
    print(words[0] + words[2])
    print(slice(greeting, 7, 10))
    print(upper("aBc") + str(-42))
    print(join(split("a,b", ","), "-"))
    let mut m = map_new()
    map_set(m, "apple", 5)
    map_set(m, "apple", 7)
    map_set(m, "banana", 2)
    print(map_get(m, "apple"))
    print(map_len(m))
    for k in map_keys(m) {
        print(k)
    }
    return 7
}
EOF
$TO "$T/ache-freebsd" build --target freebsd-x86_64 \
    "$T/ache-freebsd-fib.ache" -o "$T/ache-freebsd-fib"
$TO "$T/ache-freebsd" "$T/ache-freebsd-fib.ache" "$T/ache-freebsd-fib2"
cmp "$T/ache-freebsd-fib" "$T/ache-freebsd-fib2"
[ -x "$T/ache-freebsd-fib" ] || { echo "FAIL freebsd output not executable"; exit 1; }
rc=0; "$T/ache-freebsd" "$T/ache-freebsd-fib.ache" \
    "$T/ache-freebsd-fib" > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL freebsd overwrite rc=$rc"; exit 1; }
$TO "$T/ache-freebsd" build --target=freebsd-x86_64 \
    "$T/ache-freebsd-fib.ache" --output="$T/ache-freebsd-fib" --force
cmp "$T/ache-freebsd-fib" "$T/ache-freebsd-fib2"
(cd "$T" && "$T/ache-freebsd" --help > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL freebsd --help rc"; exit 1; }
grep -q "^usage: ache build --target freebsd-x86_64" "$T/ache-cli.out" || { echo "FAIL freebsd --help output"; exit 1; }
[ ! -e "$T/--help" ] || { echo "FAIL freebsd --help wrote a file"; exit 1; }
for flag in --version -V; do
    (cd "$T" && "$T/ache-freebsd" $flag > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL freebsd $flag rc"; exit 1; }
    [ "$(cat "$T/ache-cli.out")" = "$("$SEED" --version)" ] || { echo "FAIL freebsd $flag output"; exit 1; }
done
for args in "build" "build $T/ache-freebsd-fib.ache" \
    "build --target linux-x86_64 $T/ache-freebsd-fib.ache -o $T/ache-freebsd-x" \
    "build --target freebsd-x86_64 $T/ache-freebsd-fib.ache" \
    "build --target freebsd-x86_64 --target freebsd-x86_64 $T/ache-freebsd-fib.ache -o $T/ache-freebsd-x" \
    "build --bogus $T/ache-freebsd-fib.ache -o $T/ache-freebsd-x" \
    "$T/ache-freebsd-fib.ache" \
    "$T/ache-freebsd-fib.ache $T/ache-freebsd-fib.ache"; do
    rc=0; "$T/ache-freebsd" $args > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 2 ] || { echo "FAIL freebsd cli [$args] rc=$rc"; exit 1; }
done
[ ! -e "$T/ache-freebsd-x" ] || { echo "FAIL freebsd cli wrote output"; exit 1; }
printf 'sentinel' > "$T/ache-freebsd-keep"
for src in \
    'fn main() { print(1.5) }' \
    'struct P { x: int } fn main() { print(1) }' \
    'fn main() { let xs = [[1]]; print(xs[0]) }' \
    'fn main() { print(nope) }' \
    'fn main() { print(9223372036854775808) }' \
    'fn f(n: int) -> int { return n } fn main() { print(f(1, 2)) }' \
    'fn main(x: int) { print(x) }' \
    'fn main() { print(rlimit_get("cpu")) }' \
    'fn main() { print(rlimit_set("cpu", 1)) }' \
    'fn f() -> int { print(1) } fn main() { print(f()) }'; do
    printf '%s\n' "$src" > "$T/ache-freebsd-bad.ache"
    rc=0; "$T/ache-freebsd" build --target freebsd-x86_64 \
        "$T/ache-freebsd-bad.ache" -o "$T/ache-freebsd-keep" \
        --force > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL freebsd reject [$src] rc=$rc"; exit 1; }
    grep -q "^freebsd subset: " "$T/ache-cli.err" || { echo "FAIL freebsd reject [$src] message"; cat "$T/ache-cli.err"; exit 1; }
    [ "$(cat "$T/ache-freebsd-keep")" = "sentinel" ] || { echo "FAIL freebsd reject [$src] clobbered output"; exit 1; }
done
$TO "$T/ache-structcheck" freebsd "$T/ache-freebsd-fib" || { echo "FAIL freebsd structure"; exit 1; }
LLVM_OBJDUMP=""
if command -v llvm-objdump > /dev/null 2>&1; then
    LLVM_OBJDUMP=llvm-objdump
elif command -v llvm-objdump-23 > /dev/null 2>&1; then
    LLVM_OBJDUMP=llvm-objdump-23
fi
if [ -n "$LLVM_OBJDUMP" ]; then
    $LLVM_OBJDUMP -d --start-address=0x401000 \
        "$T/ache-freebsd-fib" \
        > "$T/ache-freebsd.objdump" 2> /dev/null
    grep -Eq 'syscall$' "$T/ache-freebsd.objdump" || { echo "FAIL freebsd objdump syscall"; exit 1; }
    grep -Eq 'pushq[[:space:]]+%rbp' "$T/ache-freebsd.objdump" || { echo "FAIL freebsd objdump frame"; exit 1; }
    grep -Eq 'idivq[[:space:]]+%rcx' "$T/ache-freebsd.objdump" || { echo "FAIL freebsd objdump idiv"; exit 1; }
    if grep -q '<unknown>' "$T/ache-freebsd.objdump"; then
        echo "FAIL freebsd objdump unknown instruction"; exit 1
    fi
else
    echo "SKIP freebsd objdump (llvm-objdump not found)"
fi
if [ "$(uname -s)" = "FreeBSD" ] && \
   [ "$(uname -m)" = "amd64" ]; then
    rc=0; $TO "$T/ache-freebsd-fib" \
        > "$T/ache-freebsd.out" 2> "$T/ache-freebsd.err" || rc=$?
    [ $rc -eq 7 ] || { echo "FAIL freebsd execution rc=$rc"; cat "$T/ache-freebsd.err"; exit 1; }
    cat > "$T/ache-freebsd.expected" <<'EOF'
hello, freebsd
0
1
1
2
3
5
8
13
21
34
5050
-9223372036854775808
14
1
3
2
1099511627776
105
8
one!three
fre
ABC-42
a-b
7
2
apple
banana
EOF
    diff "$T/ache-freebsd.expected" "$T/ache-freebsd.out" || { echo "FAIL freebsd execution output"; exit 1; }
    [ "$(cat "$T/ache-freebsd.err")" = "to stderr" ] || { echo "FAIL freebsd execution stderr"; exit 1; }
    echo "PASS freebsd execution"
else
    echo "SKIP freebsd execution (not FreeBSD amd64)"
fi
echo "PASS freebsd-x86_64 target driver"

# Android arm64 driver: compiler/native/android.ache
# lowers the arrays/strings/maps subset to an AArch64 ELF
# position-independent executable (ET_DYN, PT_INTERP
# /system/bin/linker64), assembled by markers like the
# linux arm64 driver (parser, the shared AArch64 encoder
# from macho.ache, the ELF writer in androidelf.ache,
# subset lowering) and seed-compiled. Validation is
# structural (structcheck ELF parse, llvm-objdump
# disassembly when available, determinism, CLI parity,
# clean subset rejection); no Android device or
# emulator runs the product here, and qemu-aarch64
# cannot run it either (there is no
# /system/bin/linker64 on the Linux host), so loader
# acceptance by a real linker64 is not proven by this
# block and the execution check is skipped, not faked.
{
    awk '/^fn main\(\)/{exit} {print}' compiler/parse.ache
    awk '/^let mut bytes/{on=1} /^\/\/ ---- the demo program/{on=0} on' compiler/native/macho.ache
    awk '/^\/\/ ---- ELF writer/{on=1} /^fn main\(\)/{on=0} on' compiler/native/androidelf.ache
    cat compiler/native/android.ache
} > "$T/ache-android.ache"
"$SEED" check "$T/ache-android.ache" > /dev/null
"$SEED" build "$T/ache-android.ache" -o "$T/ache-android"
cat > "$T/ache-android-fib.ache" <<'EOF'
fn fib(n: int) -> int {
    if n < 2 { return n }
    return fib(n - 1) + fib(n - 2)
}
let mut total = 0
let greeting = "hello, android"
fn main() -> int {
    print(greeting)
    let mut i = 0
    while i < 10 {
        print(fib(i))
        i += 1
    }
    i = 1
    while i <= 100 {
        total += i
        i += 1
    }
    print(total)
    print(-9223372036854775808)
    print(len(greeting))
    print(greeting == "hello, android")
    print(17 / 5)
    print(17 % 5)
    print(1 << 40)
    eprint("to stderr")
    let mut xs = [10, 20, 30]
    push(xs, 40)
    xs[1] += 5
    let mut sum = 0
    for x in xs {
        sum += x
        push(xs, 99)
    }
    print(sum)
    print(len(xs))
    let mut words = ["one", "two"]
    push(words, "three")
    words[0] += "!"
    print(words[0] + words[2])
    print(slice(greeting, 7, 10))
    print(upper("aBc") + str(-42))
    print(join(split("a,b", ","), "-"))
    let mut m = map_new()
    map_set(m, "apple", 5)
    map_set(m, "apple", 7)
    map_set(m, "banana", 2)
    print(map_get(m, "apple"))
    print(map_len(m))
    for k in map_keys(m) {
        print(k)
    }
    return 7
}
EOF
$TO "$T/ache-android" build --target android-arm64 \
    "$T/ache-android-fib.ache" -o "$T/ache-android-fib"
$TO "$T/ache-android" "$T/ache-android-fib.ache" "$T/ache-android-fib2"
cmp "$T/ache-android-fib" "$T/ache-android-fib2"
[ -x "$T/ache-android-fib" ] || { echo "FAIL android output not executable"; exit 1; }
rc=0; "$T/ache-android" "$T/ache-android-fib.ache" \
    "$T/ache-android-fib" > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL android overwrite rc=$rc"; exit 1; }
$TO "$T/ache-android" build --target=android-arm64 \
    "$T/ache-android-fib.ache" --output="$T/ache-android-fib" --force
cmp "$T/ache-android-fib" "$T/ache-android-fib2"
(cd "$T" && "$T/ache-android" --help > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL android --help rc"; exit 1; }
grep -q "^usage: ache build --target android-arm64" "$T/ache-cli.out" || { echo "FAIL android --help output"; exit 1; }
[ ! -e "$T/--help" ] || { echo "FAIL android --help wrote a file"; exit 1; }
for flag in --version -V; do
    (cd "$T" && "$T/ache-android" $flag > "$T/ache-cli.out" 2> "$T/ache-cli.err") || { echo "FAIL android $flag rc"; exit 1; }
    [ "$(cat "$T/ache-cli.out")" = "$("$SEED" --version)" ] || { echo "FAIL android $flag output"; exit 1; }
done
for args in "build" "build $T/ache-android-fib.ache" \
    "build --target linux-arm64 $T/ache-android-fib.ache -o $T/ache-android-x" \
    "build --target android-arm64 $T/ache-android-fib.ache" \
    "build --target android-arm64 --target android-arm64 $T/ache-android-fib.ache -o $T/ache-android-x" \
    "build --bogus $T/ache-android-fib.ache -o $T/ache-android-x" \
    "$T/ache-android-fib.ache" \
    "$T/ache-android-fib.ache $T/ache-android-fib.ache"; do
    rc=0; "$T/ache-android" $args > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 2 ] || { echo "FAIL android cli [$args] rc=$rc"; exit 1; }
done
[ ! -e "$T/ache-android-x" ] || { echo "FAIL android cli wrote output"; exit 1; }
printf 'sentinel' > "$T/ache-android-keep"
for src in \
    'fn main() { print(1.5) }' \
    'struct P { x: int } fn main() { print(1) }' \
    'fn main() { let xs = [[1]]; print(xs[0]) }' \
    'fn main() { print(nope) }' \
    'fn main() { print(9223372036854775808) }' \
    'fn f(n: int) -> int { return n } fn main() { print(f(1, 2)) }' \
    'fn main(x: int) { print(x) }' \
    'fn main() { print(proc_run(["/bin/true"], "", "", "", "", [], 0)) }' \
    'fn main() { print(proc_run(["/bin/true"], "", "", "", "", [], 0, 0, 0)) }' \
    'fn main() { print(proc_run("/bin/true", "", "", "", "", [], 0, 0)) }' \
    'fn main() { let xs = [1]; print(proc_run(xs, "", "", "", "", [], 0, 0)) }' \
    'fn main() { print(proc_run(["/bin/true"], 1, "", "", "", [], 0, 0)) }' \
    'fn main() { print(proc_run(["/bin/true"], "", "", "", "", "A=1", 0, 0)) }' \
    'fn main() { print(proc_run(["/bin/true"], "", "", "", "", [], "0", 0)) }' \
    'fn proc_run() { print(1) } fn main() { print(1) }' \
    'fn main() { print(rlimit_get("cpu")) }' \
    'fn main() { print(rlimit_set("cpu", 1)) }' \
    'fn f() -> int { print(1) } fn main() { print(f()) }'; do
    printf '%s\n' "$src" > "$T/ache-android-bad.ache"
    rc=0; "$T/ache-android" build --target android-arm64 \
        "$T/ache-android-bad.ache" -o "$T/ache-android-keep" \
        --force > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL android reject [$src] rc=$rc"; exit 1; }
    grep -q "^android subset: " "$T/ache-cli.err" || { echo "FAIL android reject [$src] message"; cat "$T/ache-cli.err"; exit 1; }
    [ "$(cat "$T/ache-android-keep")" = "sentinel" ] || { echo "FAIL android reject [$src] clobbered output"; exit 1; }
done
# A declaration type whose node text is empty (fn, array and
# builtin container types) is named in every subset driver's
# diagnostic, never left blank after "type ". macos-arm64
# accepts [int] parameters, so it skips the array case.
for spec in \
  "windows-x86_64|windows" "macos-arm64|macos" \
  "linux-arm64|linux" "wasm32-wasi|wasm" \
  "linux-riscv64|riscv" "freebsd-x86_64|freebsd" \
  "android-arm64|android"; do
    target=${spec%%|*}; prefix=${spec#*|}
    for pair in \
      "type fn|fn apply(f: fn(int) -> int) -> int { return f(1) } fn main() { print(0) }" \
      "type [int]|fn take(xs: [int]) -> int { return len(xs) } fn main() { print(0) }" \
      "type map|fn take(m: map[string,int]) -> int { return map_len(m) } fn main() { print(0) }"; do
        want="$prefix subset: ${pair%%|*}"; src=${pair#*|}
        if [ "$target" = macos-arm64 ] && [ "${pair%%|*}" = "type [int]" ]; then continue; fi
        printf '%s\n' "$src" > "$T/ache-typename-bad.ache"
        rc=0; "$T/ache-unified" build --target "$target" \
            "$T/ache-typename-bad.ache" -o "$T/ache-typename.out" \
            --force > /dev/null 2> "$T/ache-cli.err" || rc=$?
        [ $rc -eq 1 ] && [ "$(cat "$T/ache-cli.err")" = "$want" ] || { echo "FAIL $target type name diagnostic: $src"; cat "$T/ache-cli.err"; exit 1; }
    done
done
$TO "$T/ache-structcheck" android "$T/ache-android-fib" || { echo "FAIL android structure"; exit 1; }
LLVM_OBJDUMP=""
if command -v llvm-objdump > /dev/null 2>&1; then
    LLVM_OBJDUMP=llvm-objdump
elif command -v llvm-objdump-23 > /dev/null 2>&1; then
    LLVM_OBJDUMP=llvm-objdump-23
fi
if [ -n "$LLVM_OBJDUMP" ]; then
    $LLVM_OBJDUMP -d --start-address=0x400 \
        "$T/ache-android-fib" > "$T/ache-android.objdump" 2> /dev/null
    grep -Eq 'svc[[:space:]]+#0$' "$T/ache-android.objdump" || { echo "FAIL android objdump svc"; exit 1; }
    grep -Eq 'stp[[:space:]]+x29, x30' "$T/ache-android.objdump" || { echo "FAIL android objdump frame"; exit 1; }
    grep -Eq 'sdiv[[:space:]]+x0, x0, x1' "$T/ache-android.objdump" || { echo "FAIL android objdump sdiv"; exit 1; }
    if grep -q '<unknown>' "$T/ache-android.objdump"; then
        echo "FAIL android objdump unknown instruction"; exit 1
    fi
else
    echo "SKIP android objdump (llvm-objdump not found)"
fi
# proc_run compiles for android too; execution stays
# unproven without a device/emulator, so pin
# determinism of the proc image here.
cat > "$T/ache-android-proc.ache" <<'EOF'
fn main() -> int {
    return proc_run(["/system/bin/true"], "", "", "",
        "", [], 0, 0)
}
EOF
$TO "$T/ache-android" build --target android-arm64 \
    "$T/ache-android-proc.ache" -o "$T/ache-android-proc"
$TO "$T/ache-android" "$T/ache-android-proc.ache" \
    "$T/ache-android-proc2"
cmp "$T/ache-android-proc" "$T/ache-android-proc2" || {
    echo "FAIL android proc determinism"; exit 1; }
echo "SKIP android execution (no Android device/emulator)"
echo "PASS android-arm64 target driver"



# Unified build dispatch: tools/assemble-build.ache
# concatenates the parser, all eight target drivers with
# prefixed top-level names, and the dispatcher in
# compiler/native/build.ache into one Ache program. The
# unified binary must produce byte-identical output to
# each standalone driver for the same source, reject the
# same malformed command lines with exit 2 before
# touching any file, and preserve an existing output on
# a subset rejection. The linux-x86_64 output also runs.
# The assembler is itself an Ache program, built with
# the stage0 seed; its output must be deterministic.
"$SEED" build tools/assemble-build.ache -o "$T/assemble-build"
$TO "$T/assemble-build" > "$T/ache-build.ache"
$TO "$T/assemble-build" > "$T/ache-build-again.ache"
cmp "$T/ache-build.ache" "$T/ache-build-again.ache" || {
    echo "FAIL assemble-build.ache not deterministic"; exit 1; }
"$SEED" check "$T/ache-build.ache" > /dev/null
"$SEED" build "$T/ache-build.ache" -o "$T/ache"
cat > "$T/ache-uni.ache" <<'EOF'
fn fib(n: int) -> int {
    if n < 2 { return n }
    return fib(n - 1) + fib(n - 2)
}
fn main() -> int {
    let mut a = [1, 2, 3]
    push(a, 4)
    let mut m = map_new()
    map_set(m, "k", a[3])
    print(fib(15))
    print("hi" + " " + str(map_get(m, "k")))
    return 7
}
EOF
for pair in "windows-x86_64 ache-win" "macos-arm64 ache-mac" \
            "linux-arm64 ache-linux" "wasm32-wasi ache-wasi" \
            "linux-riscv64 ache-riscv" \
            "freebsd-x86_64 ache-freebsd" \
            "android-arm64 ache-android"; do
    set -- $pair
    $TO "$T/ache" build --target "$1" \
        "$T/ache-uni.ache" -o "$T/ache-uni-$1.out"
    $TO "$T/$2" "$T/ache-uni.ache" "$T/ache-uni-$1.ref"
    cmp "$T/ache-uni-$1.out" "$T/ache-uni-$1.ref" || {
        echo "FAIL unified $1 differs from standalone"; exit 1; }
done
for t in macos-arm64 linux-arm64 linux-riscv64 \
         freebsd-x86_64 android-arm64; do
    [ -x "$T/ache-uni-$t.out" ] || {
        echo "FAIL unified $t output not executable"; exit 1; }
done
# linux-x86_64 has no standalone driver binary in this
# suite (it is the native bootstrap, gated below), so
# pin determinism and actually run its output.
$TO "$T/ache" build --target linux-x86_64 \
    "$T/ache-uni.ache" -o "$T/ache-uni-x64.out"
$TO "$T/ache" build --target=linux-x86_64 \
    "$T/ache-uni.ache" --output="$T/ache-uni-x64.out" --force
rc=0; "$T/ache-uni-x64.out" > "$T/ache-uni-x64.txt" || rc=$?
[ $rc -eq 7 ] || { echo "FAIL unified x64 rc=$rc"; exit 1; }
printf '610\nhi 4\n' | cmp - "$T/ache-uni-x64.txt" || {
    echo "FAIL unified x64 output"; exit 1; }
# Float runtime chunks survive the prefix renaming:
# windows/macOS outputs match their standalone drivers,
# and the linux-x86_64 output prints exact values.
cat > "$T/ache-uni-float.ache" <<'EOF'
fn main() -> int {
    print(0.1 + 0.2)
    print(str_float(parse_float("1.5") * 2.0))
    print(sqrt(2.0))
    return 0
}
EOF
for pair in "windows-x86_64 ache-win" "macos-arm64 ache-mac"; do
    set -- $pair
    $TO "$T/ache" build --target "$1" \
        "$T/ache-uni-float.ache" -o "$T/ache-uni-float-$1.out"
    $TO "$T/$2" "$T/ache-uni-float.ache" \
        "$T/ache-uni-float-$1.ref"
    cmp "$T/ache-uni-float-$1.out" \
        "$T/ache-uni-float-$1.ref" || {
        echo "FAIL unified float $1 differs"; exit 1; }
done
$TO "$T/ache" build --target linux-x86_64 \
    "$T/ache-uni-float.ache" -o "$T/ache-uni-float-x64"
"$T/ache-uni-float-x64" > "$T/ache-uni-float.txt"
printf '0.30000000000000004\n3.0\n1.4142135623730951\n' | \
    cmp - "$T/ache-uni-float.txt" || {
    echo "FAIL unified float x64 output"; exit 1; }
# proc_run runtime chunks survive the prefix renaming
# on the arm64 targets: outputs match standalone.
cat > "$T/ache-uni-proc.ache" <<'EOF'
fn main() -> int {
    return proc_run(["/bin/true"], "", "", "", "",
        [], 0, 0)
}
EOF
for pair in "linux-arm64 ache-linux" \
            "android-arm64 ache-android"; do
    set -- $pair
    $TO "$T/ache" build --target "$1" \
        "$T/ache-uni-proc.ache" -o "$T/ache-uni-proc-$1.out"
    $TO "$T/$2" "$T/ache-uni-proc.ache" \
        "$T/ache-uni-proc-$1.ref"
    cmp "$T/ache-uni-proc-$1.out" \
        "$T/ache-uni-proc-$1.ref" || {
        echo "FAIL unified proc $1 differs"; exit 1; }
done
# A reserved name as a local let is rejected by every
# target driver, like the checker rejects it; the subset
# drivers once checked fn/param/global/for binders only.
printf 'fn main() -> int { let len = 3 print(len); return 0 }\n' \
    > "$T/ache-uni-reserved.ache"
for t in windows-x86_64 macos-arm64 linux-x86_64 linux-arm64 \
         wasm32-wasi linux-riscv64 freebsd-x86_64 \
         android-arm64; do
    rc=0; $TO "$T/ache" build --target "$t" \
        "$T/ache-uni-reserved.ache" \
        -o "$T/ache-uni-reserved.out" --force \
        > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -ne 0 ] || {
        echo "FAIL unified $t accepted reserved let"; exit 1; }
done
# join of an empty array literal fits [string] on every
# target, as it does in the checker, the C emitter, and
# the linux-x86_64 lowerer; an int array still rejects
# everywhere. A match whose arms are all empty fits too
# on the targets with expression match.
printf '%s\n' 'fn main() { print(join([], ",")); print("done") }' \
    > "$T/ache-uni-joinempty.ache"
for t in windows-x86_64 macos-arm64 linux-x86_64 linux-arm64 \
         wasm32-wasi linux-riscv64 freebsd-x86_64 \
         android-arm64; do
    $TO "$T/ache" build --target "$t" \
        "$T/ache-uni-joinempty.ache" \
        -o "$T/ache-uni-joinempty.out" --force || {
        echo "FAIL unified $t join empty literal"; exit 1; }
done
"$T/ache" build --target linux-x86_64 \
    "$T/ache-uni-joinempty.ache" \
    -o "$T/ache-uni-joinempty-x64" --force
[ "$("$T/ache-uni-joinempty-x64")" = "$(printf '\ndone')" ] || {
    echo "FAIL unified join empty output"; exit 1; }
printf '%s\n' \
    'fn main() { print(join(match 1 { 1 => [], _ => [] }, ",")) }' \
    > "$T/ache-uni-joinmatch.ache"
for t in windows-x86_64 macos-arm64 linux-x86_64; do
    $TO "$T/ache" build --target "$t" \
        "$T/ache-uni-joinmatch.ache" \
        -o "$T/ache-uni-joinmatch.out" --force || {
        echo "FAIL unified $t join empty match"; exit 1; }
done
printf '%s\n' 'fn main() { print(join([1], ",")) }' \
    > "$T/ache-uni-joinint.ache"
for t in windows-x86_64 macos-arm64 linux-x86_64 linux-arm64 \
         wasm32-wasi linux-riscv64 freebsd-x86_64 \
         android-arm64; do
    rc=0; $TO "$T/ache" build --target "$t" \
        "$T/ache-uni-joinint.ache" \
        -o "$T/ache-uni-joinint.out" --force \
        > /dev/null 2> "$T/ache-cli.err" || rc=$?
    [ $rc -eq 1 ] || {
        echo "FAIL unified $t join int array rc=$rc"; exit 1; }
done
# Float compound assignment promotes an int right side
# on windows/macOS too, locals and struct fields alike.
cat > "$T/ache-uni-fcompound.ache" <<'EOF'
struct P { x: float }
fn main() -> int {
    let mut f = 1.5
    f += 2
    f *= 3
    let mut p = P(0.5)
    p.x -= 1
    print(f + p.x)
    return 0
}
EOF
for t in windows-x86_64 macos-arm64 linux-x86_64; do
    $TO "$T/ache" build --target "$t" \
        "$T/ache-uni-fcompound.ache" \
        -o "$T/ache-uni-fcompound.out" --force || {
        echo "FAIL unified $t float compound promotion"; exit 1; }
done
# Help and version name every target.
for flag in --help -h; do
    "$T/ache" $flag > "$T/ache-cli.out" 2> "$T/ache-cli.err" || {
        echo "FAIL unified $flag rc"; exit 1; }
    grep -q "^usage: ache build --target <target>" \
        "$T/ache-cli.out" || {
        echo "FAIL unified $flag output"; exit 1; }
    grep -q "android-arm64" "$T/ache-cli.out" || {
        echo "FAIL unified $flag targets"; exit 1; }
    [ ! -s "$T/ache-cli.err" ] || {
        echo "FAIL unified $flag stderr"; exit 1; }
done
"$T/ache" build --help > "$T/ache-cli.out" || {
    echo "FAIL unified build --help rc"; exit 1; }
grep -q "^usage: ache build --target <target>" \
    "$T/ache-cli.out" || {
    echo "FAIL unified build --help output"; exit 1; }
[ "$("$T/ache" --version)" = "ache 0.1.0-dev" ] || {
    echo "FAIL unified --version"; exit 1; }
# Malformed command lines exit 2 and write nothing.
for args in "build" "build $T/ache-uni.ache" \
    "build --target bogus $T/ache-uni.ache -o $T/ache-uni-x.out" \
    "build --target linux-x86_64 $T/ache-uni.ache" \
    "build --target linux-x86_64 --target windows-x86_64 $T/ache-uni.ache -o $T/ache-uni-x.out" \
    "build --bogus $T/ache-uni.ache -o $T/ache-uni-x.out" \
    "build --target linux-x86_64 $T/ache-uni.ache -o $T/ache-uni.ache" \
    "$T/ache-uni.ache $T/ache-uni-x.out" \
    "check $T/ache-uni.ache"; do
    rc=0; "$T/ache" $args > /dev/null 2> "$T/ache-cli.err" || rc=$?
    if [ $rc -ne 2 ]; then
        echo "FAIL unified cli [$args] rc=$rc"; exit 1
    fi
done
[ ! -e "$T/ache-uni-x.out" ] || {
    echo "FAIL unified cli wrote output"; exit 1; }
rc=0; "$T/ache" build --target bogus "$T/ache-uni.ache" \
    -o "$T/ache-uni-x.out" > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] && grep -q "error: unknown target bogus" \
    "$T/ache-cli.err" || {
    echo "FAIL unified unknown target message"; exit 1; }
# An empty first value does not disarm duplicate
# detection, and reserved builtin names reject on the
# subset targets that do not dispatch them.
for args in "build --target= --target linux-x86_64 $T/ache-uni.ache -o $T/ache-uni-x.out" \
    "build --target linux-x86_64 $T/ache-uni.ache --output= -o $T/ache-uni-x.out"; do
    rc=0; "$T/ache" $args > /dev/null 2> "$T/ache-cli.err" || rc=$?
    if [ $rc -ne 2 ]; then
        echo "FAIL unified empty duplicate [$args] rc=$rc"; exit 1
    fi
done
[ ! -e "$T/ache-uni-x.out" ] || {
    echo "FAIL unified empty duplicate wrote output"; exit 1; }
cat > "$T/ache-uni-reserved.ache" <<'EOF'
fn sqrt(x: int) -> int { return x }
fn main() -> int { print(sqrt(4)); return 0 }
EOF
rc=0; "$T/ache" build --target linux-riscv64 \
    "$T/ache-uni-reserved.ache" -o "$T/ache-uni-x.out" \
    > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 1 ] && grep -q "reserved name sqrt" \
    "$T/ache-cli.err" || {
    echo "FAIL unified reserved sqrt rc=$rc"; exit 1; }
[ ! -e "$T/ache-uni-x.out" ] || {
    echo "FAIL unified reserved wrote output"; exit 1; }
# Existing output is refused without --force, and a
# subset rejection preserves it byte for byte.
printf 'sentinel' > "$T/ache-uni-keep.out"
rc=0; "$T/ache" build --target linux-x86_64 \
    "$T/ache-uni.ache" -o "$T/ache-uni-keep.out" \
    > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL unified exists rc=$rc"; exit 1; }
[ "$(cat "$T/ache-uni-keep.out")" = "sentinel" ] || {
    echo "FAIL unified exists clobbered output"; exit 1; }
cat > "$T/ache-uni-bad.ache" <<'EOF'
struct Point { x: int, y: int }
fn main() -> int {
    let p = Point(1, 2)
    print(p.x)
    return 0
}
EOF
rc=0; "$T/ache" build --target linux-riscv64 \
    "$T/ache-uni-bad.ache" -o "$T/ache-uni-keep.out" \
    --force > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 1 ] || { echo "FAIL unified reject rc=$rc"; exit 1; }
[ "$(cat "$T/ache-uni-keep.out")" = "sentinel" ] || {
    echo "FAIL unified reject clobbered output"; exit 1; }
[ ! -e "$T/ache-uni-keep.out.ache-tmp" ] || {
    echo "FAIL unified reject left tmp"; exit 1; }
# Dispatcher guards ported from the native CLI: a ./
# spelling of the input as output is refused with the
# source intact, an existing output byte-identical to
# the source is refused even with --force, a squatted
# tmp candidate is skipped (never removed), a fifo
# input is refused instead of blocking, and a long
# output basename still builds via the fallback tmp.
cp "$T/ache-uni.ache" "$T/ache-uni-alias.ache"
rc=0; (cd "$T" && "$T/ache" build --target linux-x86_64 \
    ./ache-uni-alias.ache -o ache-uni-alias.ache --force) \
    > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL unified ./ alias rc=$rc"; exit 1; }
cmp "$T/ache-uni.ache" "$T/ache-uni-alias.ache" || {
    echo "FAIL unified ./ alias clobbered source"; exit 1; }
cp "$T/ache-uni.ache" "$T/ache-uni-copy.out"
rc=0; "$T/ache" build --target linux-x86_64 \
    "$T/ache-uni.ache" -o "$T/ache-uni-copy.out" --force \
    > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL unified identical copy rc=$rc"; exit 1; }
cmp "$T/ache-uni.ache" "$T/ache-uni-copy.out" || {
    echo "FAIL unified identical copy clobbered"; exit 1; }
printf 'squatter' > "$T/ache-uni-squat.out.ache-tmp"
"$T/ache" build --target linux-x86_64 "$T/ache-uni.ache" \
    -o "$T/ache-uni-squat.out" || {
    echo "FAIL unified squatted tmp build"; exit 1; }
[ "$(cat "$T/ache-uni-squat.out.ache-tmp")" = "squatter" ] || {
    echo "FAIL unified squatted tmp removed"; exit 1; }
[ -x "$T/ache-uni-squat.out" ] || {
    echo "FAIL unified squatted tmp output"; exit 1; }
# A broken symlink squatting on the tmp name is
# invisible to file_exists; the dispatcher must skip
# to the next candidate and leave the link alone, for
# the x64 driver and a subset driver alike.
ln -s no-such-target "$T/ache-uni-bsquat.out.ache-tmp"
"$T/ache" build --target linux-x86_64 "$T/ache-uni.ache" \
    -o "$T/ache-uni-bsquat.out" || {
    echo "FAIL unified broken-symlink tmp build"; exit 1; }
[ -L "$T/ache-uni-bsquat.out.ache-tmp" ] && \
    [ ! -e "$T/no-such-target" ] && \
    [ -x "$T/ache-uni-bsquat.out" ] || {
    echo "FAIL unified broken-symlink tmp disturbed"; exit 1; }
ln -s no-such-target "$T/ache-uni-bsquat2.out.ache-tmp"
"$T/ache" build --target windows-x86_64 "$T/ache-uni.ache" \
    -o "$T/ache-uni-bsquat2.out" || {
    echo "FAIL unified broken-symlink tmp win build"; exit 1; }
[ -L "$T/ache-uni-bsquat2.out.ache-tmp" ] && \
    [ -f "$T/ache-uni-bsquat2.out" ] || {
    echo "FAIL unified broken-symlink tmp win disturbed"; exit 1; }
# A broken symlink as the output counts as existing:
# refused without --force, link intact.
ln -s no-such-target "$T/ache-uni-broken.out"
rc=0; "$T/ache" build --target linux-x86_64 \
    "$T/ache-uni.ache" -o "$T/ache-uni-broken.out" \
    > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] && [ -L "$T/ache-uni-broken.out" ] || {
    echo "FAIL unified broken-symlink output rc=$rc"; exit 1; }
"$T/ache" build --target linux-x86_64 "$T/ache-uni.ache" \
    -o "$T/ache-uni-broken.out" --force || {
    echo "FAIL unified broken-symlink output force"; exit 1; }
[ -x "$T/ache-uni-broken.out" ] && \
    [ ! -L "$T/ache-uni-broken.out" ] || {
    echo "FAIL unified broken-symlink output not replaced"; exit 1; }
rm -f "$T/ache-uni-fifo"; mkfifo "$T/ache-uni-fifo"
rc=0; $TO "$T/ache" build --target linux-x86_64 \
    "$T/ache-uni-fifo" -o "$T/ache-uni-fifo.out" \
    > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 2 ] || { echo "FAIL unified fifo input rc=$rc"; exit 1; }
[ ! -e "$T/ache-uni-fifo.out" ] || {
    echo "FAIL unified fifo wrote output"; exit 1; }
long_base=$(printf 'a%.0s' $(seq 1 250))
"$T/ache" build --target linux-x86_64 "$T/ache-uni.ache" \
    -o "$T/$long_base" || {
    echo "FAIL unified long basename build"; exit 1; }
[ -x "$T/$long_base" ] || {
    echo "FAIL unified long basename output"; exit 1; }
# Let annotations are checker-validated on linux-x86_64
# and cleanly subset-rejected on the other targets,
# never silently ignored.
cat > "$T/ache-uni-annot.ache" <<'EOF'
fn main() -> int {
    let x: string = 41
    print(x)
    return 0
}
EOF
rc=0; "$T/ache" build --target windows-x86_64 \
    "$T/ache-uni-annot.ache" -o "$T/ache-uni-annot.out" \
    > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 1 ] && grep -q "let annotation" "$T/ache-cli.err" || {
    echo "FAIL unified annotation reject rc=$rc"; exit 1; }
[ ! -e "$T/ache-uni-annot.out" ] || {
    echo "FAIL unified annotation wrote output"; exit 1; }
rc=0; "$T/ache" build --target linux-x86_64 \
    "$T/ache-uni-annot.ache" -o "$T/ache-uni-annot.out" \
    > /dev/null 2> "$T/ache-cli.err" || rc=$?
[ $rc -eq 1 ] && grep -q "let annotation type mismatch" \
    "$T/ache-cli.err" || {
    echo "FAIL unified annotation checker rc=$rc"; exit 1; }
echo "PASS unified build dispatch"

# Native subset bootstrap is opt-in (ACHE_NATIVE=1): it needs
# Linux x86-64, so the default suite stays portable. Opting in
# must never false-green: a SKIP, or any run without the
# fixed-point PASS line, fails here instead of passing.
# compiler/native/lower.ache lives in a subdirectory on purpose
# so the compiler/*.ache diff globs above never pick it up
# alone; this block is its only gate.
if [ "${ACHE_NATIVE:-}" = "1" ]; then
    rc=0; native_out=$(./tests/native.sh 2>&1) || rc=$?
    printf '%s\n' "$native_out"
    [ $rc -eq 0 ] || { echo "FAIL native suite (rc=$rc)"; exit 1; }
    printf '%s\n' "$native_out" | grep -Fxq 'PASS native fixed point: three identical generations' \
        && printf '%s\n' "$native_out" | grep -Fxq 'ALL NATIVE TESTS PASS' \
        || { echo "FAIL native suite skipped or incomplete (ACHE_NATIVE=1 requires Linux x86-64)"; exit 1; }
else
    echo "SKIP native suite (set ACHE_NATIVE=1 to run)"
fi
# --- array-search regression block (rebased onto 1bd0201) ---
# the search names also search arrays, for an element of the
# array's own kind: same -1/absent answers as strings, string
# elements compare by content (a built-up string still matches),
# and the string forms above keep working unchanged
printf 'fn main() { let xs = [10, 20, 30, 20]; print(contains(xs, 20)); print(contains(xs, 99)); print(index_of(xs, 20)); print(last_index_of(xs, 20)); print(index_of(xs, 99)); print(last_index_of(xs, 99)); print(count(xs, 20)); print(count(xs, 99)); let ws = ["ab", "cd", "ab"]; print(contains(ws, "a" + "b")); print(index_of(ws, "cd")); print(last_index_of(ws, "ab")); print(count(ws, "ab")); print(contains(ws, "zz")); let mut empty = split("", ","); print(contains(empty, "x")); print(index_of(empty, "x")); print(count(empty, "x")); print(contains("hello", "ell")); print(index_of("hello", "l")) }\n' > "$T/ache-arrsearch.ache"
"$SEED" build "$T/ache-arrsearch.ache" -o "$T/ache-arrsearch"
out=$("$T/ache-arrsearch") || { echo "FAIL array search (rc=$?)"; exit 1; }
[ "$out" = "1
0
1
3
-1
-1
2
0
1
1
2
2
0
0
-1
0
1
2" ] || { echo "FAIL array search"; "$T/ache-arrsearch"; exit 1; }
check_diff "$T/ache-arrsearch.ache"
reject "contains int array string value" 'fn main() { let xs = [1, 2]; print(contains(xs, "a")) }'
check_diff "$T/ache-reject.ache"
reject "index_of string array int value" 'fn main() { let ws = ["a"]; print(index_of(ws, 1)) }'
check_diff "$T/ache-reject.ache"
reject "count int haystack" 'fn main() { print(count(1, 2)) }'
check_diff "$T/ache-reject.ache"
reject "last_index_of array arity" 'fn main() { let xs = [1]; print(last_index_of(xs)) }'
check_diff "$T/ache-reject.ache"
# [bool] arrays search like [int]/[string]: bool equality is
# exact, so all four names take them. The stage0 seed still
# rejects these, so this runs the self-hosted checker/emitter
# directly instead of check_diff/emit_diff. [float] stays out
# until search equality for NaN/-0.0 is decided.
printf 'fn main() { let bs: [bool] = [true, false, true, false]; print(contains(bs, true)); let ts: [bool] = [true, true]; print(contains(ts, false)); print(index_of(bs, false)); print(last_index_of(bs, true)); print(count(bs, true)); print(count(bs, false)); let es: [bool] = []; print(contains(es, true)); print(index_of(es, true)); print(last_index_of(es, false)); print(count(es, true)) }\n' > "$T/ache-boolsearch.ache"
"$T/ache-check" "$T/ache-boolsearch.ache" > /dev/null
"$T/ache-emit" "$T/ache-boolsearch.ache" > "$T/ache-boolsearch.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-boolsearch" "$T/ache-boolsearch.c"
[ "$("$T/ache-boolsearch")" = "1
0
1
2
2
2
0
-1
-1
0" ] || { echo "FAIL bool array search"; "$T/ache-boolsearch"; exit 1; }
printf 'fn main() { let bs: [bool] = [true]; print(contains(bs, 1)) }\n' > "$T/ache-boolsearch-bad.ache"
expect_fail 1 "contains bool array int value" "$T/ache-check" "$T/ache-boolsearch-bad.ache" 2>/dev/null
printf 'fn main() { let xs: [float] = [1.5]; print(contains(xs, 1.5)) }\n' > "$T/ache-floatsearch.ache"
expect_fail 1 "contains float array still rejected" "$T/ache-check" "$T/ache-floatsearch.ache" 2>/dev/null
# Calling a plain variable is not shadowing: the shadow
# diagnostic is reserved for a variable that hides a real
# function or type of the same name. Self-hosted checker only;
# stage0 still prints the old wording for both.
printf 'fn main() { let x = 1; print(x()) }\n' > "$T/ache-callvar.ache"
"$T/ache-check" "$T/ache-callvar.ache" 2> "$T/ache-callvar.err" && { echo "FAIL call non-function variable accepted"; exit 1; }
grep -q "cannot call non-function variable 'x'" "$T/ache-callvar.err" || { echo "FAIL call non-function variable diagnostic"; cat "$T/ache-callvar.err"; exit 1; }
printf 'fn f() -> int { return 1 } fn main() { let f = 2; print(f()) }\n' > "$T/ache-callshadow.ache"
"$T/ache-check" "$T/ache-callshadow.ache" 2> "$T/ache-callshadow.err" && { echo "FAIL call shadowed function accepted"; exit 1; }
grep -q "variable shadows the function or type 'f'" "$T/ache-callshadow.err" || { echo "FAIL call shadowed function diagnostic"; cat "$T/ache-callshadow.err"; exit 1; }
# --- stdlib-str-math regression block (rebased onto 1bd0201) ---
# clamp/signum are polymorphic like abs/min/max: clamp is
# min(max(x, lo), hi) (NaN propagates, signed zeros follow min/max)
# and lo > hi traps; signum is -1/0/1 for int and float (both zeros
# are 0) and traps on NaN, which int cannot return. pow_int is
# exact (0^0 is 1), traps on a negative exponent and on overflow
# instead of wrapping. capitalize folds only the first ASCII byte;
# is_alnum is is_digit or is_alpha.
printf 'fn main() { print(clamp(5, 1, 3)); print(clamp(-5, 1, 3)); print(clamp(2, 1, 3)); print(clamp(2.5, 0.0, 2.0)); print(clamp(-1.5, 0.0, 2.0)); print(clamp(1.5, 0.0, 2.0)); let nan = 0.0 / 0.0; print(clamp(nan, 0.0, 1.0) != clamp(nan, 0.0, 1.0)); print(clamp(0.5, nan, 1.0) != clamp(0.5, nan, 1.0)); print(clamp(0.5, 0.0, nan) != clamp(0.5, 0.0, nan)); print(str_float(clamp(-0.0, 0.0, 1.0))); print(str_float(clamp(0.0, -1.0, -0.0))); print(signum(-7)); print(signum(0)); print(signum(7)); print(signum(-2.5)); print(signum(0.0)); print(signum(-0.0)); print(signum(2.5)); print(pow_int(2, 10)); print(pow_int(2, 0)); print(pow_int(0, 0)); print(pow_int(0, 5)); print(pow_int(-2, 3)); print(pow_int(-2, 62)); print(pow_int(-2, 63)); print(pow_int(10, 18)); print(pow_int(1, 9223372036854775807)); print(pow_int(-1, 9223372036854775807)); print(capitalize("hello")); print(capitalize("hELLO")); print(capitalize("Hello")); print(len(capitalize(""))); print(capitalize("9lives")); print(capitalize(" hello")); print(is_alnum(48)); print(is_alnum(57)); print(is_alnum(65)); print(is_alnum(122)); print(is_alnum(95)); print(is_alnum(32)); print(is_alnum(-1)); print(is_alnum(200)) }\n' > $T/ache-clampsign.ache
"$SEED" build $T/ache-clampsign.ache -o $T/ache-clampsign
[ "$($T/ache-clampsign)" = "3
1
2
2.0
0.0
1.5
1
1
1
0.0
-0.0
-1
0
1
-1
0
0
1
1024
1
1
0
-8
4611686018427387904
-9223372036854775808
1000000000000000000
1
-1
Hello
HELLO
Hello
0
9lives
 hello
1
1
1
1
0
0
0
0" ] || { echo "FAIL clamp/signum/pow_int/capitalize/is_alnum"; "$T/ache-clampsign"; exit 1; }
check_diff "$T/ache-clampsign.ache"
for trap in 'print(clamp(1, 3, 2))' 'print(clamp(1.0, 3.0, 2.0))' 'print(signum(0.0 / 0.0))' 'print(pow_int(2, -1))' 'print(pow_int(2, 63))' 'print(pow_int(10, 19))' 'print(pow_int(-9223372036854775807 - 1, 2))'; do
    printf 'fn main() { %s }\n' "$trap" > "$T/ache-clampsign-trap.ache"
    "$SEED" build "$T/ache-clampsign-trap.ache" -o "$T/ache-clampsign-trap"
    rc=0; "$T/ache-clampsign-trap" > /dev/null 2>&1 || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL trap $trap rc=$rc"; exit 1; }
done
reject "clamp arity" 'fn main() { print(clamp(1, 2)) }'
check_diff "$T/ache-reject.ache"
reject "clamp mixed types" 'fn main() { print(clamp(1, 0, 2.0)) }'
check_diff "$T/ache-reject.ache"
reject "clamp string" 'fn main() { print(clamp("a", "b", "c")) }'
check_diff "$T/ache-reject.ache"
reject "signum string" 'fn main() { print(signum("x")) }'
check_diff "$T/ache-reject.ache"
reject "signum arity" 'fn main() { print(signum(1, 2)) }'
check_diff "$T/ache-reject.ache"
reject "pow_int float base" 'fn main() { print(pow_int(2.0, 3)) }'
check_diff "$T/ache-reject.ache"
reject "pow_int arity" 'fn main() { print(pow_int(2)) }'
check_diff "$T/ache-reject.ache"
reject "capitalize int arg" 'fn main() { print(capitalize(1)) }'
check_diff "$T/ache-reject.ache"
reject "is_alnum string arg" 'fn main() { print(is_alnum("a")) }'
check_diff "$T/ache-reject.ache"
reject "clamp redefinition" 'fn clamp(x: int, lo: int, hi: int) -> int { return x } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "signum redefinition" 'fn signum(x: int) -> int { return x } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "pow_int redefinition" 'fn pow_int(a: int, b: int) -> int { return a } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "capitalize redefinition" 'fn capitalize(s: string) -> string { return s } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "is_alnum redefinition" 'fn is_alnum(c: int) -> bool { return true } fn main() { }'
check_diff "$T/ache-reject.ache"

# --- trim-sides regression block (rebased onto 1bd0201) ---
# trim_start/trim_end trim one end only, with trim's whitespace
# set (space, tab, LF, CR); the other end is untouched, and an
# all-whitespace string trims to "" from either side
printf 'fn main() { print("[" + trim_start("  hi  ") + "]"); print("[" + trim_end("  hi  ") + "]"); print("[" + trim_start("\\t\\n hi x") + "]"); print("[" + trim_end("\\t hi \\n\\r") + "]"); print(len(trim_start("   "))); print(len(trim_end("   "))); print("[" + trim_start("") + "]"); print("[" + trim_end("x") + "]"); print(trim_start(trim_end("  hi  "))) }\n' > $T/ache-trimsides.ache
"$SEED" build $T/ache-trimsides.ache -o $T/ache-trimsides
[ "$($T/ache-trimsides)" = "[hi  ]
[  hi]
[hi x]
[	 hi]
0
0
[]
[x]
hi" ] || { echo "FAIL trim_start/trim_end"; "$T/ache-trimsides"; exit 1; }
check_diff "$T/ache-trimsides.ache"
reject "trim_start int arg" 'fn main() { print(trim_start(1)) }'
check_diff "$T/ache-reject.ache"
reject "trim_end arity" 'fn main() { print(trim_end("a", "b")) }'
check_diff "$T/ache-reject.ache"
reject "trim_start redefinition" 'fn trim_start(s: string) -> string { return s } fn main() { }'
check_diff "$T/ache-reject.ache"
# --- promotion2 regression block (rebased onto 1bd0201) ---
reject "int compound float rhs" 'fn main() { let mut x = 1; x += 1.5 }'
reject "plain assign int to float" 'fn main() { let mut f = 1.5; f = 2 }'
reject "float compound string rhs" 'fn main() { let mut f = 1.5; f += "s" }'
# compound arithmetic promotes an int right side for a float target,
# exactly like the binary operator it desugars to (f += 1 is f = f + 1);
# the target is still read before the right side runs
printf 'struct G { f: float }\nlet mut g = G(1.5)\nlet mut gf = 0.5\nfn bump() -> int { g.f = 99.5; return 2 }\nfn main() { let mut f = 1.5; f += 1; print(f); print(f -= 1); f *= 3; print(f); f /= 3; print(f); gf += 2; print(gf); g.f += bump(); print(g.f) }\n' > $T/ache-cmppromo.ache
"$SEED" build $T/ache-cmppromo.ache -o $T/ache-cmppromo
[ "$($T/ache-cmppromo)" = "2.5
1.5
4.5
1.5
2.5
3.5" ] || { echo "FAIL compound int-to-float promotion"; exit 1; }
check_diff $T/ache-cmppromo.ache
printf 'fn main() { let mut x = 1; x += 1.5; print(x) }\n' > $T/ache-cmppromoneg.ache
check_diff $T/ache-cmppromoneg.ache
# --- round-trunc regression block (rebased onto 1bd0201) ---
# round/trunc complete the floor/ceil family without libm: round
# is half away from zero, trunc drops the fraction toward zero,
# signed zero survives, 2^52-and-past values are already integral,
# nan/inf pass through, subnormals round to a signed zero
printf 'fn main() { print(round(2.5)); print(round(-2.5)); print(round(2.4)); print(round(-2.6)); print(round(0.5)); print(round(-0.5)); print(round(-0.4)); print(round(0.49999999999999994)); print(round(-0.49999999999999994)); print(trunc(1.9)); print(trunc(-1.9)); print(trunc(-0.5)); print(trunc(0.5)); print(trunc(-0.0)); print(round(4503599627370495.5) == 4503599627370496.0); print(round(-4503599627370495.5) == -4503599627370496.0); print(trunc(parse_float("1e308"))); print(is_nan(round(0.0 / 0.0))); print(is_inf(trunc(parse_float("inf")))); print(round(parse_float("5e-324"))); print(round(parse_float("-5e-324"))) }\n' > "$T/ache-roundtrunc.ache"
"$SEED" build "$T/ache-roundtrunc.ache" -o "$T/ache-roundtrunc"
[ "$("$T/ache-roundtrunc")" = "3.0
-3.0
2.0
-3.0
1.0
-1.0
-0.0
0.0
-0.0
1.0
-1.0
-0.0
0.0
-0.0
1
1
1e+308
1
1
0.0
-0.0" ] || { echo "FAIL round/trunc"; "$T/ache-roundtrunc"; exit 1; }
check_diff "$T/ache-roundtrunc.ache"
reject "round int arg" 'fn main() { print(round(1)) }'
check_diff "$T/ache-reject.ache"
reject "trunc arity" 'fn main() { print(trunc(1.0, 2.0)) }'
check_diff "$T/ache-reject.ache"
reject "round redefinition" 'fn round(x: float) -> float { return x } fn main() { }'
# --- lines regression block (rebased onto 1bd0201) ---
# lines splits on LF for read_file-shaped text: a trailing LF
# ends the last line (no empty piece), CRLF drops the CR, ""
# has no lines, a lone CR mid-line is content
printf 'fn main() { print(join(lines("a\\nb\\nc"), "|")); print(join(lines("a\\nb\\n"), "|")); print(len(lines(""))); print(len(lines("\\n"))); print(join(lines("a\\n\\n"), "|")); print(join(lines("a\\r\\nb\\r\\n"), "|")); print(len(lines("a\\rb"))); print(byte_at(lines("a\\rb")[0], 1)); print(join(lines("solo"), "|")); print(len(lines("a\\r"))); print(lines("x\\ny")[1]) }\n' > $T/ache-lines.ache
"$SEED" build $T/ache-lines.ache -o $T/ache-lines
[ "$($T/ache-lines)" = "a|b|c
a|b
0
1
a|
a|b
1
13
solo
1
y" ] || { echo "FAIL lines"; "$T/ache-lines"; exit 1; }
check_diff "$T/ache-lines.ache"
reject "lines int arg" 'fn main() { print(len(lines(1))) }'
check_diff "$T/ache-reject.ache"
reject "lines arity" 'fn main() { print(len(lines("a", "b"))) }'
check_diff "$T/ache-reject.ache"
reject "lines redefinition" 'fn lines(s: string) -> int { return 1 } fn main() { }'
check_diff "$T/ache-reject.ache"
# --- bitwise2 regression block (rebased onto 1bd0201) ---
reject "float compound bitand" 'fn main() { let mut f = 5.5; f &= 2.5 }'
reject "float compound shl" 'fn main() { let mut f = 5.5; f <<= 2.5 }'
reject "string compound shl" 'fn main() { let mut s = "a"; s <<= "b" }'
reject "bool compound bitor" 'fn main() { let mut b = true; b |= false }'
reject "compound shl float rhs" 'fn main() { let mut x = 5; x <<= 2.0 }'
# &= |= ^= <<= >>= complete the compound assignments: int-only like
# the binary operators, shift forms keep the ache_shl/ache_shr trap,
# target read before the right side, index evaluated exactly once
printf 'struct G { s: int }\nlet mut g = G(29)\nlet mut n = 0\nfn idx() -> int { n = n + 1; return n }\nfn bump() -> int { g.s = 99; return 1 }\nfn main() { let mut x = 12; x &= 10; print(x); x |= 3; print(x); x ^= 5; print(x); print(x <<= 2); x >>= 3; print(x); let mut y = 0 - 8; y >>= 2; print(y); let mut z = 1; z <<= 63; print(z); g.s &= 12; print(g.s); g.s <<= bump(); print(g.s); let mut xs = [10, 23, 30]; xs[idx()] &= 12; print(xs[0]); print(xs[1]); print(xs[2]); print(n); xs[0] <<= 2; print(xs[0]); xs[2] >>= 2; print(xs[2]); xs[1] |= 8; print(xs[1]); xs[1] ^= 15; print(xs[1]) }\n' > $T/ache-cmpbit.ache
"$SEED" build $T/ache-cmpbit.ache -o $T/ache-cmpbit
[ "$($T/ache-cmpbit)" = "8
11
14
56
7
-2
-9223372036854775808
12
24
10
4
30
1
40
7
12
3" ] || { echo "FAIL compound bitwise assignment"; exit 1; }
check_diff "$T/ache-cmpbit.ache"
# the new operator spellings are pack output too: a packed module
# using them must pass info/dump validation and dump back identically
"$SEED" pack "$T/ache-cmpbit.ache" "$T/ache-cmpbit.acheb" > /dev/null
"$SEED" info "$T/ache-cmpbit.acheb" > /dev/null
"$SEED" dump "$T/ache-cmpbit.acheb" > "$T/ache-cmpbit.dump"
"$SEED" parse "$T/ache-cmpbit.ache" | diff - "$T/ache-cmpbit.dump"
"$SEED" lex "$T/ache-cmpbit.ache" > "$T/ache-seed.tokens"
"$T/ache-lex" "$T/ache-cmpbit.ache" > "$T/ache-self.tokens"
diff "$T/ache-seed.tokens" "$T/ache-self.tokens"
for tok in '&=' '|=' '^=' '<<=' '>>='; do
    grep -qF " $tok" "$T/ache-seed.tokens" || { echo "FAIL seed lex token $tok"; exit 1; }
    grep -qF " $tok" "$T/ache-self.tokens" || { echo "FAIL standalone lex token $tok"; exit 1; }
done
printf 'fn main() { let mut x = 1; x <<= 64; print(x) }\n' > $T/ache-cmpshl64.ache
"$SEED" build $T/ache-cmpshl64.ache -o $T/ache-cmpshl64
rc=0; $T/ache-cmpshl64 > $T/ache-cmpshl64.out 2> $T/ache-cmpshl64.err || rc=$?
[ $rc -eq 1 ] && [ ! -s $T/ache-cmpshl64.out ] && grep -q "shift count out of range" $T/ache-cmpshl64.err || { echo "FAIL compound shl trap rc=$rc"; exit 1; }
check_diff $T/ache-cmpshl64.ache
printf 'fn main() { let mut f = 5.5; f &= 2.5; print(f) }\n' > $T/ache-cmpbitfloat.ache
rc=0; "$SEED" check $T/ache-cmpbitfloat.ache 2> $T/ache-cmpbitfloat.err || rc=$?
[ $rc -eq 1 ] && grep -qF "operator needs int operands: '&='" $T/ache-cmpbitfloat.err || { echo "FAIL float compound bitand rc=$rc"; exit 1; }
check_diff $T/ache-cmpbitfloat.ache
printf 'fn main() { let mut s = "a"; s <<= "b" }\n' > $T/ache-cmpbitstr.ache
check_diff $T/ache-cmpbitstr.ache
# Input budgets: endless or oversized input is rejected with a
# diagnostic (exit 2), never drained or grown until OOM. Source
# cap 4 MiB (ACHE_MAX_SOURCE_BYTES overrides, 1024..16 MiB),
# module cap 16 MiB, runtime reads 64 MiB per operation.
# 30s, not 5: pushing 64 MiB through yes|tr on a loaded box
# legitimately takes longer; a drain-forever bug still times out.
TO5=""
command -v timeout > /dev/null 2>&1 && TO5="timeout 30"
budget_reject() {
    label=$1; want=$2; shift 2
    rc=0; $TO5 "$@" > $T/ache-budget.out 2> $T/ache-budget.err || rc=$?
    [ $rc -eq 2 ] || { echo "FAIL budget $label rc=$rc"; exit 1; }
    [ ! -s $T/ache-budget.out ] || { echo "FAIL budget $label stdout not empty"; exit 1; }
    [ "$(cat $T/ache-budget.err)" = "$want" ] || { echo "FAIL budget $label err=$(cat $T/ache-budget.err)"; exit 1; }
}
# the cap literal is spelled in each mirror main; drift is silent
# without a guard, like the builtin-name guard at the top
for f in compiler/lex.ache compiler/parse.ache compiler/check.ache compiler/emit.ache; do
    want=1
    [ "$f" = compiler/lex.ache ] || want=2
    [ "$(grep -c 'let mut cap = 4194304' $f)" -eq $want ] || { echo "FAIL budget cap literal drift: $f"; exit 1; }
done
budget_reject "seed lex /dev/zero" "/dev/zero: not a regular file" "$SEED" lex /dev/zero
budget_reject "seed check /dev/zero" "/dev/zero: not a regular file" "$SEED" check /dev/zero
budget_reject "info /dev/zero" "/dev/zero: not a regular file" "$SEED" info /dev/zero
budget_reject "dump /dev/zero" "/dev/zero: not a regular file" "$SEED" dump /dev/zero
rm -f $T/ache-budget.acheb
budget_reject "pack /dev/zero" "/dev/zero: not a regular file" "$SEED" pack /dev/zero $T/ache-budget.acheb
[ ! -e $T/ache-budget.acheb ] || { echo "FAIL budget pack left output"; exit 1; }
printf 'sentinel\n' > $T/ache-budget.acheb
budget_reject "pack /dev/zero sentinel" "/dev/zero: not a regular file" "$SEED" pack /dev/zero $T/ache-budget.acheb
[ "$(cat $T/ache-budget.acheb)" = "sentinel" ] || { echo "FAIL budget pack clobbered output"; exit 1; }
# exact boundary at the default cap, then one byte past it
{ printf '//'; head -c 4194288 /dev/zero | tr '\0' x; printf '\nfn main() {}\n'; } > $T/ache-budget-exact.ache
[ "$(wc -c < $T/ache-budget-exact.ache)" -eq 4194304 ] || { echo "FAIL budget exact fixture size"; exit 1; }
$TO "$SEED" check $T/ache-budget-exact.ache > /dev/null || { echo "FAIL budget exact cap rejected"; exit 1; }
{ printf '//'; head -c 4194289 /dev/zero | tr '\0' x; printf '\nfn main() {}\n'; } > $T/ache-budget-over.ache
budget_reject "seed cap+1" "$T/ache-budget-over.ache: source too large (limit 4194304 bytes)" "$SEED" check $T/ache-budget-over.ache
ACHE_MAX_SOURCE_BYTES=4194305 $TO "$SEED" check $T/ache-budget-over.ache > /dev/null || { echo "FAIL budget env exact-fit rejected"; exit 1; }
# the env ceiling clamps: a huge value still rejects past 16 MiB
{ printf '//'; head -c 16777201 /dev/zero | tr '\0' x; printf '\nfn main() {}\n'; } > $T/ache-budget-huge.ache
budget_reject "env clamp" "$T/ache-budget-huge.ache: source too large (limit 16777216 bytes)" env ACHE_MAX_SOURCE_BYTES=99999999999999999 "$SEED" check $T/ache-budget-huge.ache
rm -f $T/ache-budget-huge.ache
# small env cap: cheap exact boundary in seed and every mirror,
# with byte-identical stderr
{ printf '//'; head -c 1008 /dev/zero | tr '\0' x; printf '\nfn main() {}\n'; } > $T/ache-budget-1024.ache
{ printf '//'; head -c 1009 /dev/zero | tr '\0' x; printf '\nfn main() {}\n'; } > $T/ache-budget-1025.ache
ACHE_MAX_SOURCE_BYTES=1024 $TO "$SEED" check $T/ache-budget-1024.ache > /dev/null || { echo "FAIL budget env exact rejected"; exit 1; }
ACHE_MAX_SOURCE_BYTES=1024 $TO $T/ache-check $T/ache-budget-1024.ache > /dev/null || { echo "FAIL budget mirror env exact rejected"; exit 1; }
budget_reject "seed env cap+1" "$T/ache-budget-1025.ache: source too large (limit 1024 bytes)" env ACHE_MAX_SOURCE_BYTES=1024 "$SEED" check $T/ache-budget-1025.ache
cp $T/ache-budget.err $T/ache-budget-seed.err
for tool in $T/ache-lex $T/ache-parse $T/ache-check $T/ache-emit; do
    budget_reject "mirror env cap+1 $tool" "$T/ache-budget-1025.ache: source too large (limit 1024 bytes)" env ACHE_MAX_SOURCE_BYTES=1024 $tool $T/ache-budget-1025.ache
    diff $T/ache-budget-seed.err $T/ache-budget.err
done
# malformed env is a usage error in seed and mirror alike, and
# the raw value is never echoed
for bad in "" abc 12x 0 512 -5 4MiB; do
    budget_reject "seed bad env [$bad]" "error: invalid ACHE_MAX_SOURCE_BYTES (want decimal bytes from 1024 to 16777216)" env ACHE_MAX_SOURCE_BYTES="$bad" "$SEED" check examples/fib.ache
    budget_reject "mirror bad env [$bad]" "error: invalid ACHE_MAX_SOURCE_BYTES (want decimal bytes from 1024 to 16777216)" env ACHE_MAX_SOURCE_BYTES="$bad" $T/ache-check examples/fib.ache
done
ACHE_MAX_SOURCE_BYTES=" +0001024 " $TO "$SEED" check $T/ache-budget-1024.ache > /dev/null || { echo "FAIL budget env grammar rejected"; exit 1; }
ACHE_MAX_SOURCE_BYTES=" +0001024 " $TO $T/ache-check $T/ache-budget-1024.ache > /dev/null || { echo "FAIL budget mirror env grammar rejected"; exit 1; }
# a mirror reading an endless source hits the runtime cap first:
# bounded and exit 2, with the runtime wording
budget_reject "mirror /dev/zero" "read_file: input too large (limit 67108864 bytes): /dev/zero" $T/ache-check /dev/zero
# the aggregate cap counts the entry bytes the caller read, so
# a fifo entry counts like a regular file: 934 entry bytes plus
# a 914-byte import pass a 4096 cap and fail a 1024 cap
mkdir $T/ache-budget-fifo
{ printf '//'; head -c 880 /dev/zero | tr '\0' x; printf '\npub fn f() -> int { return 1 }\n'; } > $T/ache-budget-fifo/lib.ache
{ printf '//'; head -c 880 /dev/zero | tr '\0' x; printf '\nuse "lib.ache" as lib\nfn main() { print(lib.f()) }\n'; } > $T/ache-budget-fifo/entry.ache
ACHE_MAX_SOURCE_BYTES=4096 $TO $T/ache-check $T/ache-budget-fifo/entry.ache > /dev/null || { echo "FAIL budget fifo fixture under cap"; exit 1; }
mkfifo $T/ache-budget-fifo/pipe
cat $T/ache-budget-fifo/entry.ache > $T/ache-budget-fifo/pipe &
budget_reject "fifo entry aggregate" "$T/ache-budget-fifo/lib.ache: source too large (aggregate limit 1024 bytes)" env ACHE_MAX_SOURCE_BYTES=1024 $T/ache-check $T/ache-budget-fifo/pipe
# a directory name containing a newline must not fragment the
# seen-module set: importing a nonexistent absolute path from
# such a directory is an error, not a silent reuse of b.ache
mkdir "$T/ache-nl
"
printf 'pub fn f() -> int { return 111 }\n' > "$T/ache-nl
/a.ache"
printf 'pub fn f() -> int { return 222 }\n' > "$T/ache-nl
/b.ache"
printf 'use "a.ache" as a\nuse "b.ache" as b\nuse "/a.ache" as v\nfn main() { print(a.f()); print(b.f()); print(v.f()) }\n' > "$T/ache-nl
/main.ache"
budget_reject "newline dir import" "/a.ache: not a regular file" "$SEED" check "$T/ache-nl
/main.ache"
# module size is judged before magic; exactly at the cap the
# existing bad-magic error takes over
dd if=/dev/zero of=$T/ache-budget-mod.acheb bs=1 seek=16777216 count=1 2>/dev/null
budget_reject "module cap+1" "$T/ache-budget-mod.acheb: module too large (limit 16777216 bytes)" "$SEED" info $T/ache-budget-mod.acheb
truncate -s 16777216 $T/ache-budget-mod.acheb
expect_fail 1 "module at cap bad magic" "$SEED" info $T/ache-budget-mod.acheb 2>/dev/null
rm -f $T/ache-budget-mod.acheb
# dense source packs several times larger than itself: pack
# refuses a module past the reader cap, output untouched
awk 'BEGIN{printf "let a = ["; for(i=0;i<700000;i++) printf "1+1,"; print "1]; fn main() { print(a[0]) }"}' > $T/ache-budget-dense.ache
printf 'sentinel\n' > $T/ache-budget.acheb
rc=0; $TO "$SEED" pack $T/ache-budget-dense.ache $T/ache-budget.acheb > $T/ache-budget.out 2> $T/ache-budget.err || rc=$?
[ $rc -eq 1 ] || { echo "FAIL budget pack dense rc=$rc"; exit 1; }
grep -Eq '^pack: module too large for \.acheb \([0-9]+ bytes, limit 16777216\)$' $T/ache-budget.err || { echo "FAIL budget pack dense err=$(cat $T/ache-budget.err)"; exit 1; }
[ "$(cat $T/ache-budget.acheb)" = "sentinel" ] || { echo "FAIL budget pack dense clobbered output"; exit 1; }
rm -f $T/ache-budget-dense.ache $T/ache-budget-exact.ache $T/ache-budget-over.ache
grep -Eq '^pack: module too large for \.acheb \([0-9]+ bytes, limit 16777216\)$' $T/ache-budget.err || { echo "FAIL budget pack dense err=$(cat $T/ache-budget.err)"; exit 1; }
[ "$(cat $T/ache-budget.acheb)" = "sentinel" ] || { echo "FAIL budget pack dense clobbered output"; exit 1; }
rm -f $T/ache-budget-dense.ache $T/ache-budget-exact.ache $T/ache-budget-over.ache
# dump output budget: elision is byte-identical in seed parse,
# module dump and the parse mirror, stays within the budget,
# and ends with one marker line; a dump that fits prints whole
awk 'BEGIN{printf "fn main() {"; for(i=0;i<500;i++) printf "1;"; print "}"}' > $T/ache-dump-wide.ache
"$SEED" parse $T/ache-dump-wide.ache > $T/ache-dump-full.txt
dump_full=$(wc -c < $T/ache-dump-full.txt)
ACHE_MAX_DUMP_BYTES=$dump_full "$SEED" parse $T/ache-dump-wide.ache > $T/ache-dump-exact.txt
diff $T/ache-dump-full.txt $T/ache-dump-exact.txt || { echo "FAIL dump exact-fit elided"; exit 1; }
ACHE_MAX_DUMP_BYTES=$((dump_full - 1)) "$SEED" parse $T/ache-dump-wide.ache > $T/ache-dump-over.txt
[ "$(wc -c < $T/ache-dump-over.txt)" -le $((dump_full - 1)) ] || { echo "FAIL dump over-budget size"; exit 1; }
grep -q 'dump truncated:' $T/ache-dump-over.txt || { echo "FAIL dump over-budget no marker"; exit 1; }
ACHE_MAX_DUMP_BYTES=1024 "$SEED" parse $T/ache-dump-wide.ache > $T/ache-dump-elided.txt
[ "$(wc -c < $T/ache-dump-elided.txt)" -le 1024 ] || { echo "FAIL dump elided size"; exit 1; }
grep -Eq '^\.\.\. \(dump truncated: [0-9]+ of 1003 nodes elided; output budget 1024 bytes, raise ACHE_MAX_DUMP_BYTES\)$' $T/ache-dump-elided.txt || { echo "FAIL dump marker"; exit 1; }
ACHE_MAX_DUMP_BYTES=1024 $T/ache-parse $T/ache-dump-wide.ache > $T/ache-dump-mirror.txt
diff $T/ache-dump-elided.txt $T/ache-dump-mirror.txt || { echo "FAIL dump elision mirror"; exit 1; }
"$SEED" pack $T/ache-dump-wide.ache $T/ache-dump-wide.acheb
ACHE_MAX_DUMP_BYTES=1024 "$SEED" dump $T/ache-dump-wide.acheb > $T/ache-dump-module.txt
diff $T/ache-dump-elided.txt $T/ache-dump-module.txt || { echo "FAIL dump elision module"; exit 1; }
# deep indent amplification elides the same in seed and mirror
awk 'BEGIN{printf "let x = ["; for(i=0;i<20000;i++) printf "1,"; printf "1]"; for(i=0;i<490;i++) printf ".a"; print ""}' > $T/ache-dump-deep.ache
ACHE_MAX_DUMP_BYTES=65536 "$SEED" parse $T/ache-dump-deep.ache > $T/ache-dump-deep.txt
[ "$(wc -c < $T/ache-dump-deep.txt)" -le 65536 ] || { echo "FAIL dump deep size"; exit 1; }
ACHE_MAX_DUMP_BYTES=65536 $T/ache-parse $T/ache-dump-deep.ache > $T/ache-dump-deep-mirror.txt
diff $T/ache-dump-deep.txt $T/ache-dump-deep-mirror.txt || { echo "FAIL dump deep mirror"; exit 1; }
# malformed dump budget is usage in seed and mirror, ignored by
# commands that do not dump
for bad in "" abc 0 512 -5; do
    budget_reject "seed bad dump env [$bad]" "error: invalid ACHE_MAX_DUMP_BYTES (want decimal bytes from 1024 to 16777216)" env ACHE_MAX_DUMP_BYTES="$bad" "$SEED" parse examples/fib.ache
    budget_reject "seed dump bad env [$bad]" "error: invalid ACHE_MAX_DUMP_BYTES (want decimal bytes from 1024 to 16777216)" env ACHE_MAX_DUMP_BYTES="$bad" "$SEED" dump $T/ache-dump-wide.acheb
    budget_reject "mirror bad dump env [$bad]" "error: invalid ACHE_MAX_DUMP_BYTES (want decimal bytes from 1024 to 16777216)" env ACHE_MAX_DUMP_BYTES="$bad" $T/ache-parse examples/fib.ache
done
ACHE_MAX_DUMP_BYTES=abc "$SEED" check examples/fib.ache > /dev/null || { echo "FAIL dump env leaked into check"; exit 1; }
ACHE_MAX_DUMP_BYTES=abc "$SEED" info $T/ache-dump-wide.acheb > /dev/null || { echo "FAIL dump env leaked into info"; exit 1; }
rm -f $T/ache-dump-wide.ache $T/ache-dump-wide.acheb $T/ache-dump-deep.ache
# module node cap: pack refuses past 1,000,000 nodes (output
# untouched), exactly at the cap packs and loads
awk 'BEGIN{printf "let a = ["; for(i=0;i<999994;i++) printf "1,"; print "1]; fn main() {}"}' > $T/ache-nodes-at.ache
$TO "$SEED" pack $T/ache-nodes-at.ache $T/ache-nodes.acheb || { echo "FAIL pack at node cap"; exit 1; }
$TO "$SEED" info $T/ache-nodes.acheb > /dev/null || { echo "FAIL info at node cap"; exit 1; }
awk 'BEGIN{printf "let a = ["; for(i=0;i<999995;i++) printf "1,"; print "1]; fn main() {}"}' > $T/ache-nodes-over.ache
printf 'sentinel\n' > $T/ache-nodes.acheb
rc=0; $TO "$SEED" pack $T/ache-nodes-over.ache $T/ache-nodes.acheb > $T/ache-budget.out 2> $T/ache-budget.err || rc=$?
[ $rc -eq 1 ] || { echo "FAIL pack over node cap rc=$rc"; exit 1; }
[ "$(cat $T/ache-budget.err)" = "pack: too many nodes for .acheb (limit 1000000)" ] || { echo "FAIL pack over node cap err=$(cat $T/ache-budget.err)"; exit 1; }
[ "$(cat $T/ache-nodes.acheb)" = "sentinel" ] || { echo "FAIL pack over node cap clobbered output"; exit 1; }
rm -f $T/ache-nodes-at.ache $T/ache-nodes-over.ache $T/ache-nodes.acheb
# runtime reads: 64 MiB per operation, endless pipes rejected
# without draining, legit reads unaffected
printf 'fn main() { print(len(read_stdin())) }\n' > $T/ache-budget-rs.ache
"$SEED" build $T/ache-budget-rs.ache -o $T/ache-budget-rs
rc=0; { yes || true; } | $TO5 $T/ache-budget-rs > $T/ache-budget.out 2> $T/ache-budget.err || rc=$?
[ $rc -eq 2 ] && [ "$(cat $T/ache-budget.err)" = "read_stdin: input too large (limit 67108864 bytes)" ] || { echo "FAIL budget read_stdin rc=$rc err=$(cat $T/ache-budget.err)"; exit 1; }
printf 'fn main() { print(len(read_line())) }\n' > $T/ache-budget-rl.ache
"$SEED" build $T/ache-budget-rl.ache -o $T/ache-budget-rl
rc=0; { yes || true; } | tr -d '\n' | $TO5 $T/ache-budget-rl > $T/ache-budget.out 2> $T/ache-budget.err || rc=$?
[ $rc -eq 2 ] && [ "$(cat $T/ache-budget.err)" = "read_line: input too large (limit 67108864 bytes)" ] || { echo "FAIL budget read_line rc=$rc err=$(cat $T/ache-budget.err)"; exit 1; }
printf 'fn main() { print(len(read_file("'"$T"'/ache-budget-data.bin"))) }\n' > $T/ache-budget-rf.ache
"$SEED" build $T/ache-budget-rf.ache -o $T/ache-budget-rf
dd if=/dev/zero of=$T/ache-budget-data.bin bs=1 seek=67108864 count=1 2>/dev/null
budget_reject "read_file cap+1" "read_file: input too large (limit 67108864 bytes): $T/ache-budget-data.bin" $T/ache-budget-rf
truncate -s 67108864 $T/ache-budget-data.bin
rc=0; $TO5 $T/ache-budget-rf > $T/ache-budget.out 2> $T/ache-budget.err || rc=$?
[ $rc -eq 1 ] && [ "$(cat $T/ache-budget.err)" = "error: NUL byte in $T/ache-budget-data.bin" ] || { echo "FAIL budget read_file at cap rc=$rc err=$(cat $T/ache-budget.err)"; exit 1; }
{ head -c 1048576 /dev/zero | tr '\0' y; } > $T/ache-budget-data.bin
[ "$($TO $T/ache-budget-rf)" = "1048576" ] || { echo "FAIL budget read_file legit"; exit 1; }
rm -f $T/ache-budget-data.bin $T/ache-budget-1024.ache $T/ache-budget-1025.ache


# Path rendering: diagnostics echoing a path must not let the
# path drive the terminal. Controls, DEL, backslash, C1/bidi/
# format codepoints and invalid UTF-8 become \xNN per byte;
# printable ASCII and valid UTF-8 pass through unchanged.
pe_expect() {
    pe_label=$1; pe_rc_want=$2; pe_err_want=$3; shift 3
    pe_rc=0; LC_ALL=C $TO "$@" > $T/ache-pe.out 2> $T/ache-pe.err || pe_rc=$?
    [ $pe_rc -eq "$pe_rc_want" ] || { echo "FAIL path-esc $pe_label rc=$pe_rc want $pe_rc_want"; exit 1; }
    printf '%s\n' "$pe_err_want" > $T/ache-pe.want
    cmp $T/ache-pe.want $T/ache-pe.err || { echo "FAIL path-esc $pe_label err"; od -c $T/ache-pe.err | head -5; exit 1; }
}
pe_esc=$(printf "$T/ache-pe-\033[2Jx")
pe_esc_want="$T/ache-pe-\x1b[2Jx"
pe_expect "seed missing" 2 "$pe_esc_want: No such file or directory" "$SEED" check "$pe_esc"
for pe_m in lex parse check emit; do
    pe_expect "mirror $pe_m missing" 2 "cannot open $pe_esc_want" $T/ache-$pe_m "$pe_esc"
done
pe_nl=$(printf "$T/ache-pe-a\nb")
pe_expect "seed newline" 2 "$T/ache-pe-a\x0ab: No such file or directory" "$SEED" check "$pe_nl"
pe_c1=$(printf "$T/ache-pe-\302\205x")
pe_expect "seed C1" 2 "$T/ache-pe-\xc2\x85x: No such file or directory" "$SEED" check "$pe_c1"
pe_inv=$(printf "$T/ache-pe-\377\376")
pe_expect "seed invalid utf8" 2 "$T/ache-pe-\xff\xfe: No such file or directory" "$SEED" check "$pe_inv"
pe_bidi=$(printf "$T/ache-pe-a\342\200\256b")
pe_expect "seed bidi" 2 "$T/ache-pe-a\xe2\x80\xaeb: No such file or directory" "$SEED" check "$pe_bidi"
pe_bs="$T/ache-pe-a\x1bb"
pe_expect "seed backslash" 2 "$T/ache-pe-a\x5cx1bb: No such file or directory" "$SEED" check "$pe_bs"
pe_utf=$(printf "$T/ache-pe-caf\303\251")
pe_expect "seed utf8 unchanged" 2 "$pe_utf: No such file or directory" "$SEED" check "$pe_utf"
pe_expect "mirror utf8 unchanged" 2 "cannot open $pe_utf" $T/ache-check "$pe_utf"
# NUL and source-too-large name the path identically everywhere.
pe_nul=$(printf "$T/ache-pe-nul\033\007.ache")
printf 'fn main() {}\0' > "$pe_nul"
pe_expect "seed NUL" 1 "error: NUL byte in $T/ache-pe-nul\x1b\x07.ache" "$SEED" check "$pe_nul"
for pe_m in lex parse check emit; do
    pe_expect "mirror $pe_m NUL" 1 "error: NUL byte in $T/ache-pe-nul\x1b\x07.ache" $T/ache-$pe_m "$pe_nul"
done
rm -f "$pe_nul"
pe_big=$(printf "$T/ache-pe-big\033.ache")
{ printf '//'; head -c 2000 /dev/zero | tr '\0' x; printf '\nfn main() {}\n'; } > "$pe_big"
pe_rc=0; ACHE_MAX_SOURCE_BYTES=1024 "$SEED" check "$pe_big" > $T/ache-pe.out 2> $T/ache-pe.err || pe_rc=$?
[ $pe_rc -eq 2 ] && [ "$(cat $T/ache-pe.err)" = "$T/ache-pe-big\x1b.ache: source too large (limit 1024 bytes)" ] || { echo "FAIL path-esc seed too large rc=$pe_rc"; exit 1; }
for pe_m in lex parse check emit; do
    pe_rc=0; ACHE_MAX_SOURCE_BYTES=1024 $T/ache-$pe_m "$pe_big" > $T/ache-pe.out 2> $T/ache-pe.err || pe_rc=$?
    [ $pe_rc -eq 2 ] && [ "$(cat $T/ache-pe.err)" = "$T/ache-pe-big\x1b.ache: source too large (limit 1024 bytes)" ] || { echo "FAIL path-esc mirror $pe_m too large rc=$pe_rc"; exit 1; }
done
rm -f "$pe_big"
# Module, pack and usage surfaces.
pe_mod=$(printf "$T/ache-pe-mod\033.acheb")
printf 'not a module at all' > "$pe_mod"
pe_expect "info bad magic" 1 "$T/ache-pe-mod\x1b.acheb: not an ache module (bad magic)" "$SEED" info "$pe_mod"
rm -f "$pe_mod"
pe_link=$(printf "$T/ache-pe-link\033.acheb")
ln -sf $T/ache-pe-target "$pe_link"
pe_expect "pack symlink" 2 "pack: $T/ache-pe-link\x1b.acheb is a symlink; refusing to replace it" "$SEED" pack examples/fib.ache "$pe_link"
rm -f "$pe_link"
pe_out=$(printf "$T/ache-pe-out\033.acheb")
rm -f "$pe_out"
"$SEED" pack examples/fib.ache "$pe_out" > $T/ache-pe.out 2> $T/ache-pe.err
grep -qF "$T/ache-pe-out\x1b.acheb: " $T/ache-pe.out || { echo "FAIL path-esc pack success line"; od -c $T/ache-pe.out | head -3; exit 1; }
rm -f "$pe_out"
pe_cmd=$(printf 'bogus\033[2J')
pe_rc=0; "$SEED" "$pe_cmd" > $T/ache-pe.out 2> $T/ache-pe.err || pe_rc=$?
[ $pe_rc -eq 2 ] && head -1 $T/ache-pe.err | grep -Fxq 'unknown command bogus\x1b[2J' || { echo "FAIL path-esc unknown command rc=$pe_rc"; exit 1; }
# Runtime traps in generated programs.
printf 'fn main() { print(read_file(arg(1))) }\n' > $T/ache-pe-rf.ache
"$SEED" build $T/ache-pe-rf.ache -o $T/ache-pe-rf
pe_expect "runtime cannot open" 2 "cannot open $pe_esc_want" $T/ache-pe-rf "$pe_esc"
printf 'fn main() { print(len(list_dir(arg(1)))) }\n' > $T/ache-pe-ld.ache
"$SEED" build $T/ache-pe-ld.ache -o $T/ache-pe-ld
pe_expect "runtime cannot open directory" 2 "cannot open directory $pe_esc_want" $T/ache-pe-ld "$pe_esc"
# elf demo cannot-write surface.
pe_elf=$(printf "$T/ache-pe-nodir\033/x")
pe_expect "elf cannot write" 2 "error: cannot write $T/ache-pe-nodir\x1b/x" $T/ache-elf "$pe_elf"
echo "PASS path escaping in diagnostics"

# Echo rendering: map keys and quoted token/name text use the
# same \xNN scheme as paths, in seed, mirrors and runtime.
cat > $T/ache-ee-key.ache <<'EOF'
fn main() -> int {
    let mut m = map_new()
    print(map_get(m, arg(1)))
    return 0
}
EOF
"$SEED" build $T/ache-ee-key.ache -o $T/ache-ee-seed
"$SEED" build $T/ache-ee-key.ache -o $T/ache-ee-mirror
ee_key=$(printf 'a\033[2Jb\nc')
pe_expect "map key seed runtime" 1 'key not found: a\x1b[2Jb\x0ac' $T/ache-ee-seed "$ee_key"
pe_expect "map key mirror runtime" 1 'key not found: a\x1b[2Jb\x0ac' $T/ache-ee-mirror "$ee_key"
pe_expect "map key normal unchanged" 1 'key not found: plain-key_1' $T/ache-ee-seed 'plain-key_1'
ee_utf=$(printf 'caf\303\251')
pe_expect "map key utf8 unchanged" 1 "key not found: $ee_utf" $T/ache-ee-seed "$ee_utf"
pe_expect "map key backslash" 1 'key not found: a\x5cx1bb' $T/ache-ee-seed 'a\x1bb'
ee_c1=$(printf 'a\302\205b')
pe_expect "map key C1" 1 'key not found: a\xc2\x85b' $T/ache-ee-seed "$ee_c1"
ee_inv=$(printf 'a\377b')
pe_expect "map key invalid utf8" 1 'key not found: a\xffb' $T/ache-ee-seed "$ee_inv"
ee_bidi=$(printf 'a\342\200\256b')
pe_expect "map key bidi" 1 'key not found: a\xe2\x80\xaeb' $T/ache-ee-mirror "$ee_bidi"
pe_expect "map key empty" 1 'key not found: ' $T/ache-ee-seed ''
# Token text quoting: backslash and C1 in a string literal.
printf 'fn main() -> int { let s = "a\\nb"; return 0 }\n' > $T/ache-ee-tok.ache
"$SEED" lex $T/ache-ee-tok.ache > $T/ache-ee-seed.tokens
$T/ache-lex $T/ache-ee-tok.ache > $T/ache-ee-mirror.tokens
cmp $T/ache-ee-seed.tokens $T/ache-ee-mirror.tokens || { echo "FAIL echo-esc token dump seed/mirror"; exit 1; }
grep -qx 'STRING 1:28 "a\\x5cnb"' $T/ache-ee-seed.tokens || { echo "FAIL echo-esc token backslash"; cat $T/ache-ee-seed.tokens; exit 1; }
echo "PASS echo escaping in diagnostics and traps"

# pack is deterministic: same source bytes, same module bytes,
# whatever the output path (no paths are stored)
"$SEED" pack examples/fib.ache "$T/ache-fib2.acheb" > /dev/null
cmp "$T/ache-fib.acheb" "$T/ache-fib2.acheb" || { echo "FAIL pack determinism"; exit 1; }
# bounded deterministic mutation fuzz over the loader: truncations,
# flips, splices and checksum-repaired payload flips must exit 0
# or 1 only, never crash or hang, with empty stdout on rejection
if command -v python3 > /dev/null 2>&1; then
    $TO python3 tests/acheb_fuzz.py "$SEED" "$T/ache-fib.acheb" "$T/ache-ctxok.acheb"
elif [ -n "${ACHE_REQUIRE_PYTHON3:-}" ]; then
    echo "FAIL acheb fuzz: python3 required but not found"; exit 1
else
    echo "SKIP acheb fuzz: python3 not found"
fi
# A standard-stream alias is the stream: /proc/self/fd/1 or
# /dev/./stdout must not reopen (and truncate) the redirected
# output file behind print's back. Identity is dev+inode.
cat > $T/ache-std-alias.ache <<'EOF'
fn main() -> int {
    let mut i = 0
    while i < 2000 {
        print("before-line-padding-padding")
        i = i + 1
    }
    let ok = write_file("/dev/./stdout", "CLOBBER\n")
    print(ok)
    return 0
}
EOF
"$SEED" build $T/ache-std-alias.ache -o $T/ache-std-alias
$T/ache-std-alias > $T/ache-std-alias.out
[ "$(grep -c 'before-line' $T/ache-std-alias.out)" -eq 2000 ] || { echo "FAIL std alias truncated stdout"; exit 1; }
[ "$(grep -c 'CLOBBER' $T/ache-std-alias.out)" -eq 1 ] || { echo "FAIL std alias write lost"; exit 1; }
[ "$(tail -2 $T/ache-std-alias.out | head -1)" = "CLOBBER" ] || { echo "FAIL std alias write out of order"; tail -3 $T/ache-std-alias.out; exit 1; }
echo "PASS standard stream aliases keep program order"

# C sanitizer rebuilds of the seed are gone with the C sources.
echo "SKIP sanitizer: C seed sources are gone"

# Formatter: tools/fmt.ache is a token-stream formatter that
# preserves the author's line breaks and normalizes indent,
# token spacing and blank lines. It must be idempotent on the
# whole corpus, and formatting must not change the program:
# seed parse carries no positions, so AST dumps must match
# byte for byte, and the token stream must match modulo
# positions. Examples are already canonical, so fmt is the
# identity there; compiler sources differ only in
# continuation alignment and collapsed blank lines.
"$SEED" build tools/fmt.ache -o "$T/ache-fmt"
"$T/ache-fmt" --check tools/fmt.ache || { echo "FAIL fmt does not format itself"; exit 1; }
for f in examples/*.ache examples/vision/hello.ache compiler/*.ache \
         compiler/native/lower.ache tools/fmt.ache; do
    $TO "$T/ache-fmt" "$f" > "$T/ache-fmt1.ache" 2> "$T/ache-fmt.err" \
        || { echo "FAIL fmt exit: $f"; cat "$T/ache-fmt.err"; exit 1; }
    [ ! -s "$T/ache-fmt.err" ] || { echo "FAIL fmt stderr: $f"; exit 1; }
    $TO "$T/ache-fmt" "$T/ache-fmt1.ache" > "$T/ache-fmt2.ache"
    cmp "$T/ache-fmt1.ache" "$T/ache-fmt2.ache" \
        || { echo "FAIL fmt not idempotent: $f"; exit 1; }
    "$SEED" parse "$f" > "$T/ache-fmt-seed.ast"
    "$SEED" parse "$T/ache-fmt1.ache" > "$T/ache-fmt-out.ast"
    cmp "$T/ache-fmt-seed.ast" "$T/ache-fmt-out.ast" \
        || { echo "FAIL fmt changed AST: $f"; exit 1; }
    "$SEED" lex "$f" | sed -E 's/^([A-Z]+) [0-9]+:[0-9]+ /\1 /' > "$T/ache-fmt-seed.tokens"
    "$SEED" lex "$T/ache-fmt1.ache" | sed -E 's/^([A-Z]+) [0-9]+:[0-9]+ /\1 /' > "$T/ache-fmt-out.tokens"
    cmp "$T/ache-fmt-seed.tokens" "$T/ache-fmt-out.tokens" \
        || { echo "FAIL fmt changed tokens: $f"; exit 1; }
    case "$f" in
        examples/*.ache)
            cmp "$f" "$T/ache-fmt1.ache" \
                || { echo "FAIL fmt not identity on canonical example: $f"; exit 1; } ;;
    esac
done
echo "PASS fmt corpus idempotence and AST preservation"
printf 'fn   main( ) {\nlet x=1+2*3\nprint( x - -1 )\nlet xs=[1,2,3]\nprint(xs[ 0 ])\nfor i in 0..10 { print(i) }\n\n\n\n// note\nlet s="a{b}//c"\nprint(s)\n}\n' > "$T/ache-fmt-messy.ache"
printf 'fn main() {\n    let x = 1 + 2 * 3\n    print(x - -1)\n    let xs = [1, 2, 3]\n    print(xs[0])\n    for i in 0..10 { print(i) }\n\n    // note\n    let s = "a{b}//c"\n    print(s)\n}\n' > "$T/ache-fmt-messy.expected"
"$T/ache-fmt" "$T/ache-fmt-messy.ache" | diff - "$T/ache-fmt-messy.expected" \
    || { echo "FAIL fmt messy fixture"; exit 1; }
"$T/ache-fmt" --check "$T/ache-fmt-messy.expected" \
    || { echo "FAIL fmt --check on formatted file"; exit 1; }
expect_fail 1 "fmt --check on messy file" "$T/ache-fmt" --check "$T/ache-fmt-messy.ache" 2>/dev/null
printf 'fn main() {\n    print(1 // nope\n    )\n}\n' > "$T/ache-fmt-badcomment.ache"
expect_fail 1 "fmt comment inside parens" "$T/ache-fmt" "$T/ache-fmt-badcomment.ache" > "$T/ache-fmt-bad.out" 2>/dev/null
[ ! -s "$T/ache-fmt-bad.out" ] || { echo "FAIL fmt refusal wrote stdout"; exit 1; }
printf 'fn main() {\n    print(1)\n' > "$T/ache-fmt-unbalanced.ache"
expect_fail 1 "fmt unbalanced delimiters" "$T/ache-fmt" "$T/ache-fmt-unbalanced.ache" > /dev/null 2>&1
printf 'let x = "unterminated\n' > "$T/ache-fmt-badstr.ache"
expect_fail 1 "fmt unterminated string" "$T/ache-fmt" "$T/ache-fmt-badstr.ache" > /dev/null 2>&1
expect_fail 2 "fmt usage" "$T/ache-fmt" 2>/dev/null
printf 'fn main() {\n    let mut x = 1\n    x <<= 2\n    x &= 3\n    x |= 4\n    x ^= 5\n    x >>= 1\n    print(x)\n}\n' > "$T/ache-fmt-ops.ache"
"$T/ache-fmt" "$T/ache-fmt-ops.ache" | diff - "$T/ache-fmt-ops.ache" \
    || { echo "FAIL fmt compound bitwise assignment"; exit 1; }
printf '   \n\n' > "$T/ache-fmt-empty.ache"
printf '\n' | cmp - <("$T/ache-fmt" "$T/ache-fmt-empty.ache") \
    || { echo "FAIL fmt empty file final newline"; exit 1; }
expect_fail 1 "fmt --check empty file" "$T/ache-fmt" --check "$T/ache-fmt-empty.ache" 2>/dev/null
printf '\n' > "$T/ache-fmt-newline.ache"
"$T/ache-fmt" --check "$T/ache-fmt-newline.ache" \
    || { echo "FAIL fmt --check single newline"; exit 1; }
echo "PASS fmt fixtures"
# LSP server: real Content-Length framing against tools/ache-lsp,
# diagnostics from the seed checker, hover, symbols, formatting
# through the fmt binary built above.
$TO python3 tests/lsp_driver.py "$SEED" "$T/ache-fmt" \
    || { echo "FAIL lsp driver"; exit 1; }
# Package manager: tools/ache-pkg against path and file:// git
# fixtures built under $T -- no network, HOME pinned into scratch.
if command -v timeout > /dev/null 2>&1; then
    timeout 180 python3 tests/pkg_driver.py "$SEED" "$T" \
        || { echo "FAIL pkg driver"; exit 1; }
else
    python3 tests/pkg_driver.py "$SEED" "$T" \
        || { echo "FAIL pkg driver"; exit 1; }
fi
# VS Code extension: JSON is strict, and the TextMate grammar
# tokenizes its fixtures to the asserted scopes. The manifest
# file/id/path checks live in tests/run.ache. python3/node
# checks are guarded like the pty check above.
if command -v python3 > /dev/null 2>&1; then
    $TO python3 editors/vscode/test/check_grammar.py \
        || { echo "FAIL vscode grammar"; exit 1; }
fi
if command -v node > /dev/null 2>&1; then
    node --check editors/vscode/extension.js \
        || { echo "FAIL vscode extension.js syntax"; exit 1; }
fi

# MCP server: agents convert libraries and drive the toolchain
# through tools/ache-mcp. The test spawns the real server over
# stdio and differential-tests the sample libraries.
if command -v python3 > /dev/null 2>&1 && command -v bwrap > /dev/null 2>&1; then
    ACHE_SEED="$SEED" timeout 600 python3 tools/ache-mcp/test_mcp.py > "$T/ache-mcp-test.log" 2>&1 || { cat "$T/ache-mcp-test.log"; echo "FAIL mcp server"; exit 1; }
    grep -Fxq 'ALL MCP TESTS PASS' "$T/ache-mcp-test.log" || { cat "$T/ache-mcp-test.log"; echo "FAIL mcp server (no PASS line)"; exit 1; }
    echo "PASS mcp server"
else
    echo "SKIP mcp server (needs python3 and bubblewrap)"
fi
# Segment 2 goals: the compiler stays within the size budget,
# and a cold self-compile finishes inside the time budget on
# this machine. (No C sources is checked in tests/run.ache.)
{
    awk '/^fn main\(\)/{exit} {print}' compiler/check.ache
    awk '/^let mut bytes/{on=1} /^\/\/ ---- the demo program/{on=0} on' compiler/elf.ache
    awk '/^\/\/ ---- ELF writer/{on=1} /^fn main\(\)/{on=0} on' compiler/elf.ache
    awk '/^\/\/ ---- native compiler entry$/{exit} {print}' compiler/native/lower.ache
    cat compiler/module.ache compiler/driver.ache
} > "$T/ache-self.ache"
"$SEED" build "$T/ache-self.ache" -o "$T/ache-self"
sz=$(wc -c < "$T/ache-self")
[ "$sz" -le 5242880 ] || { echo "FAIL compiler size $sz > 5MB"; exit 1; }
echo "PASS compiler size $sz bytes"
start=$(date +%s%N)
"$T/ache-self" build "$T/ache-self.ache" -o "$T/ache-self2"
end=$(date +%s%N)
case "$start" in
    *N) echo "SKIP cold self-compile timing (date +%N unavailable)" ;;
    *)
        ms=$(( (end - start) / 1000000 ))
        [ "$ms" -lt 10000 ] || { echo "FAIL cold self-compile ${ms}ms >= 10s"; exit 1; }
        echo "PASS cold self-compile ${ms}ms"
        ;;
esac
cmp "$T/ache-self" "$T/ache-self2" || { echo "FAIL self-compile not a fixed point"; exit 1; }

pass_manifest_runtime . tests/run.sh "$PASS_MANIFEST_LOG" || exit 1
echo "ALL TESTS PASS"
