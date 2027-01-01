#!/bin/bash
# pipefail: a crashing producer must not hide behind a succeeding diff.
set -eo pipefail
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
# A hang is a failure, not a slow pass. timeout is GNU coreutils;
# where it is absent (stock macOS) the checks simply run unwrapped.
TO=""
command -v timeout > /dev/null 2>&1 && TO="timeout 30"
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
cc -O2 -Wall -Wextra -Werror -o "$SEED" seed/ache.c seed/native_build.c
# Sync guard: the builtin name set is written three times (seed
# is_builtin_name, is_reserved in check.ache and emit.ache). The
# native compiler runs the checker, so lower.ache keeps no copy.
# Adding a builtin to fewer than all three must fail here.
# (Prelude byte-identity is already locked by emit_diff below.)
awk '/static int is_builtin_name/,/^}/' seed/ache.c | grep -o '"[a-z_][a-z_0-9]*"' | tr -d '"' | sort > "$T/ache-names-seed.txt"
awk '/fn is_reserved/,/^}/' compiler/check.ache | grep -o '"[a-z_][a-z_0-9]*"' | tr -d '"' | sort > "$T/ache-names-check.txt"
awk '/fn is_reserved/,/^}/' compiler/emit.ache | grep -o '"[a-z_][a-z_0-9]*"' | tr -d '"' | sort > "$T/ache-names-emit.txt"
diff "$T/ache-names-seed.txt" "$T/ache-names-check.txt" || { echo "FAIL builtin names drift: seed vs check.ache"; exit 1; }
diff "$T/ache-names-seed.txt" "$T/ache-names-emit.txt" || { echo "FAIL builtin names drift: seed vs emit.ache"; exit 1; }
out=$(uniq -d "$T/ache-names-seed.txt") || { echo "FAIL duplicate builtin name (rc=$?)"; exit 1; }
[ -z "$out" ] || { echo "FAIL duplicate builtin name"; exit 1; }
# Same drift guard for the global-initializer walk depth limit, which
# is also written three times (seed, check.ache, emit.ache): a long
# call chain from a global initializer must hit the same limit in all
# three, or emit rejects programs check accepts.
for f in seed/ache.c compiler/check.ache compiler/emit.ache; do
    grep -Eo 'init_depth > [0-9]+' "$f"
done > "$T/ache-init-depth.txt"
out=$(sort -u "$T/ache-init-depth.txt" | wc -l) || { echo "FAIL init_depth limit drift (rc=$?)"; exit 1; }
out2=$(wc -l < "$T/ache-init-depth.txt") || { echo "FAIL init_depth limit drift (rc=$?)"; exit 1; }
[ "$out" -eq 1 ] && [ "$out2" -eq 3 ] || { echo "FAIL init_depth limit drift"; cat "$T/ache-init-depth.txt"; exit 1; }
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
"$SEED" emit-c examples/hello.ache > "$T/ache-hello-ex.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-hello-ex" "$T/ache-hello-ex.c"
"$T/ache-hello-ex" | diff - tests/hello.expected
"$SEED" emit-c examples/fib.ache > "$T/ache-fib.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-fib" "$T/ache-fib.c"
"$T/ache-fib" | diff - tests/fib.expected
"$SEED" emit-c examples/arrays.ache > "$T/ache-arrays.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-arrays" "$T/ache-arrays.c"
"$T/ache-arrays" | diff - tests/arrays.expected
"$SEED" emit-c examples/structs.ache > "$T/ache-structs.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-structs" "$T/ache-structs.c"
"$T/ache-structs" | diff - tests/structs.expected
"$SEED" emit-c examples/io.ache > "$T/ache-io.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-io" "$T/ache-io.c"
# the io example writes ache-io-test.txt in its working
# directory: run it inside the scratch dir, so the suite
# writes nothing in-tree (as .gitignore states) and parallel
# runs in one checkout cannot race on that file
(cd "$T" && "$T/ache-io") 2>/dev/null | diff - tests/io.expected
[ "$(cat "$T/ache-io-test.txt")" = "ache io works" ] || { echo "FAIL io example scratch file"; exit 1; }
"$SEED" emit-c examples/maps.ache > "$T/ache-maps.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-maps" "$T/ache-maps.c"
"$T/ache-maps" | diff - tests/maps.expected
"$SEED" emit-c examples/globals.ache > "$T/ache-globals.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-globals" "$T/ache-globals.c"
"$T/ache-globals" | diff - tests/globals.expected
"$SEED" emit-c examples/strings.ache > "$T/ache-strings.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-strings" "$T/ache-strings.c"
"$T/ache-strings" | diff - tests/strings.expected
"$SEED" emit-c examples/enums.ache > "$T/ache-enums.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-enums" "$T/ache-enums.c"
"$T/ache-enums" | diff - tests/enums.expected
"$SEED" emit-c examples/match.ache > "$T/ache-match.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-match" "$T/ache-match.c"
"$T/ache-match" | diff - tests/match.expected
"$SEED" emit-c examples/types.ache > "$T/ache-types.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-types" "$T/ache-types.c"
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
printf 'fn main() { print(0x1F + 1_000) print(1.5e3) print("a\\nb") }\n' > "$T/ache-lits.ache"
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
printf 'struct P { x: int }\nstruct Q { p: P }\nfn main() { let mut a = Q(P(1)) a.p.x += 2 print(a.p.x) }\n' > "$T/ache-assignchain.ache"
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
"$SEED" emit-c compiler/lex.ache > "$T/ache-lex.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-lex" "$T/ache-lex.c"
"$SEED" emit-c compiler/parse.ache > "$T/ache-parse.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-parse" "$T/ache-parse.c"
"$SEED" emit-c compiler/emit.ache > "$T/ache-emit.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-emit" "$T/ache-emit.c"
emit_diff() {
    se=0; $TO "$SEED" emit-c "$1" > "$T/ache-seed.c" 2> "$T/ache-seed.err" || se=$?
    ee=0; $TO "$T/ache-emit" "$1" > "$T/ache-self.c" 2> "$T/ache-self.err" || ee=$?
    if [ $se -ne $ee ]; then echo "FAIL emit exit differs: $1"; exit 1; fi
    # Equal is not enough: both sides crashing, hanging or missing
    # identically must not pass. Fixtures exist, so 2 (usage/IO) is
    # a harness error here too; only 0 (accept) and 1 (reject) pass.
    [ $se -le 1 ] || { echo "FAIL emit exit not clean: $1 (rc=$se)"; exit 1; }
    diff "$T/ache-seed.c" "$T/ache-self.c"
    diff "$T/ache-seed.err" "$T/ache-self.err"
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
"$SEED" emit-c "$T/ache-cronly.ache" > "$T/ache-cronly.c" 2> "$T/ache-seed.err"
[ ! -s "$T/ache-seed.err" ] || { echo "FAIL CR-only emit stderr not empty"; exit 1; }
cc -O2 -Wall -Wextra -Werror -o "$T/ache-cronly" "$T/ache-cronly.c"
out=$("$T/ache-cronly" 2> "$T/ache-cronly.err") || { echo "FAIL CR-only program output (rc=$?)"; exit 1; }
[ "$out" = "42" ] && [ ! -s "$T/ache-cronly.err" ] || { echo "FAIL CR-only program output"; exit 1; }
"$SEED" emit-c "$T/ache-crcomment.ache" > "$T/ache-crcomment.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-crcomment" "$T/ache-crcomment.c"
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
printf 'fn main() { let m = map_new() print(map_get(m, "A\033]52;c;aGVsbG8=\007B")) }\n' > "$T/ache-ctrlkey.ache"
"$SEED" emit-c "$T/ache-ctrlkey.ache" > "$T/ache-ctrlkey.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-ctrlkey" "$T/ache-ctrlkey.c"
rc=0; "$T/ache-ctrlkey" > /dev/null 2> "$T/ache-ctrl.err" || rc=$?
[ $rc -eq 1 ] || { echo "FAIL ctrl key exit rc=$rc"; exit 1; }
grep -qF 'key not found: A\x1b]52;c;aGVsbG8=\x07B' "$T/ache-ctrl.err" || { echo "FAIL map key not escaped"; cat "$T/ache-ctrl.err"; exit 1; }
if grep -q "$(printf '\033')" "$T/ache-ctrl.err"; then echo "FAIL map key raw ESC"; exit 1; fi
printf 'fn main() { print(read_file("no\033[31msuch")) }\n' > "$T/ache-ctrlpath.ache"
"$SEED" emit-c "$T/ache-ctrlpath.ache" > "$T/ache-ctrlpath.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-ctrlpath" "$T/ache-ctrlpath.c"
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
"$SEED" emit-c "$T/ache-nuldata.ache" > "$T/ache-nuldata.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-nuldata" "$T/ache-nuldata.c"
err=$("$T/ache-nuldata" 2>&1 >/dev/null) || true
[ "$err" = "error: NUL byte in $T/ache-nuldata.bin" ] || { echo "FAIL read_file NUL message: $err"; exit 1; }
printf 'fn main() { print("a\\tb\\rc") }\n' > "$T/ache-escapes.ache"
"$SEED" emit-c "$T/ache-escapes.ache" > "$T/ache-escapes.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-escapes" "$T/ache-escapes.c"
out=$("$T/ache-escapes" | od -An -c | tr -d ' \n') || { echo "FAIL tab/cr escapes (rc=$?)"; exit 1; }
[ "$out" = 'a\tb\rc\n' ] || { echo "FAIL tab/cr escapes"; exit 1; }
# check command: accepts runnable programs, rejects name errors
for f in examples/arrays.ache examples/enums.ache examples/fib.ache \
         examples/globals.ache examples/hello.ache examples/io.ache \
         examples/maps.ache \
         examples/match.ache examples/strings.ache examples/structs.ache \
         examples/types.ache \
         compiler/lex.ache compiler/parse.ache; do
    "$SEED" check "$f" > /dev/null
done
printf 'fn main() { print(nope) }\n' > "$T/ache-undef.ache"
expect_fail 1 "undefined name accepted" "$SEED" check "$T/ache-undef.ache" 2>/dev/null
printf 'fn main() { let x = 1\n x = 2 }\n' > "$T/ache-immut.ache"
expect_fail 1 "immutable assignment accepted" "$SEED" check "$T/ache-immut.ache" 2>/dev/null
# checker written in Ache must match the seed check command exactly:
# stdout, stderr and exit code, on every source file and on bad programs
"$SEED" emit-c compiler/check.ache > "$T/ache-check.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-check" "$T/ache-check.c"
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
for f in examples/*.ache examples/vision/hello.ache compiler/*.ache; do check_diff "$f"; done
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
            "6 error 7:21: match arms have different types in 'match'"; do
    set -- $spec; n=$1; shift
    rc=0; "$SEED" check "$T/ache-tn$n.ache" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-seed.out" ] && [ "$(cat "$T/ache-seed.err")" = "$*" ] || { echo "FAIL type-name diagnostic $n rc=$rc"; cat "$T/ache-seed.out" "$T/ache-seed.err"; exit 1; }
    check_diff "$T/ache-tn$n.ache"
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
            "8 error 2:3: undefined function 'nosuchfn'" \
            "9 error 3:9: wrong argument count for 'f'" \
            "10 error 5:1: for needs a range or array in 'for'" \
            "11 error 3:3: invalid assignment target '='" \
            "12 error 2:1: cannot add these types with '+'" \
            "13 error 3:3: push value type mismatch: 'push'" \
            "14 error 4:3: assignment type mismatch with '='" \
            "15 error 3:9: argument type mismatch in call to 'take'" \
            "16 error 2:3: return type mismatch in 'return'" \
            "17 error 1:5: cannot bind a void value to 'g'" \
            "18 error 5:5: unknown variant 'Nope'" \
            "19 error 3:11: cannot call enum type, construct a variant of 'Shape'" \
            "20 error 2:4: duplicate function 'f'" \
            "21 error 2:6: reserved builtin name 'print'" \
            "22 error 1:4: function may finish without returning a value: 'f'" \
            "23 error 2:3: duplicate field 'x' in 'S'" \
            "24 error 3:3: cannot print this type with 'print'"; do
    set -- $spec; n=$1; shift
    rc=0; "$SEED" check "$T/ache-pos$n.ache" > "$T/ache-seed.out" 2> "$T/ache-seed.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-seed.out" ] && [ "$(cat "$T/ache-seed.err")" = "$*" ] || { echo "FAIL diagnostic position $n rc=$rc"; cat "$T/ache-seed.out" "$T/ache-seed.err"; exit 1; }
    check_diff "$T/ache-pos$n.ache"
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
for n in 1 2 3 4 5 6 7; do check_diff "$T/ache-div$n.ache"; done
for n in 1 2 3 4 5; do "$SEED" check "$T/ache-div$n.ache" > /dev/null || { echo "FAIL diverging body $n rejected"; exit 1; }; done
expect_fail 1 "while-true break accepted as returning" "$SEED" check "$T/ache-div6.ache" 2>/dev/null
expect_fail 1 "if-false return accepted as returning" "$SEED" check "$T/ache-div7.ache" 2>/dev/null
# accepted diverging bodies must also emit -Werror-clean C: the
# exit builtin is noreturn, so an exit-only body is not a
# missing return in C either
for n in 1 2 3 4 5; do
    "$SEED" emit-c "$T/ache-div$n.ache" > "$T/ache-div$n.c"
    cc -O2 -Wall -Wextra -Werror -o "$T/ache-div$n" "$T/ache-div$n.c"
done
out=$("$T/ache-div3") || { echo "FAIL diverging if-true value (rc=$?)"; exit 1; }
[ "$out" = "1" ] || { echo "FAIL diverging if-true value"; exit 1; }
out=$("$T/ache-div4") || { echo "FAIL diverging if-false value (rc=$?)"; exit 1; }
[ "$out" = "2" ] || { echo "FAIL diverging if-false value"; exit 1; }
expect_fail 1 "diverging exit body" "$T/ache-div2"
# the smallest int is spellable: magnitude 2^63 directly under a
# unary minus, decimal or hex, in expressions and match patterns;
# bare, overshot, or after a binary minus it stays out of range,
# and the two spellings duplicate as match arms
printf 'fn main() { print(-9223372036854775808) print(-0x8000000000000000) }\n' > "$T/ache-minint1.ache"
printf 'fn main() { print(9223372036854775808) }\n' > "$T/ache-minint2.ache"
printf 'fn main() { print(-9223372036854775809) }\n' > "$T/ache-minint3.ache"
printf 'fn main() { print(-0x8000000000000001) }\n' > "$T/ache-minint4.ache"
printf 'fn main() { print(0 - 9223372036854775808) }\n' > "$T/ache-minint5.ache"
printf 'fn main() { let x = -9223372036854775808 print(match x { -0x8000000000000000 => 7, _ => 8 }) }\n' > "$T/ache-minint6.ache"
printf 'fn main() { let x = 0 print(match x { -9223372036854775808 => 1, -0x8000000000000000 => 2, _ => 3 }) }\n' > "$T/ache-minint7.ache"
for n in 1 2 3 4 5 6 7; do check_diff "$T/ache-minint$n.ache"; done
"$SEED" check "$T/ache-minint1.ache" > /dev/null || { echo "FAIL smallest int rejected"; exit 1; }
"$SEED" check "$T/ache-minint6.ache" > /dev/null || { echo "FAIL smallest int pattern rejected"; exit 1; }
for n in 2 3 4 5 7; do expect_fail 1 "minint$n accepted" "$SEED" check "$T/ache-minint$n.ache" 2>/dev/null; done
"$SEED" emit-c "$T/ache-minint1.ache" > "$T/ache-minint.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-minint" "$T/ache-minint.c"
out=$("$T/ache-minint") || { echo "FAIL smallest int value (rc=$?)"; exit 1; }
[ "$out" = "-9223372036854775808
-9223372036854775808" ] || { echo "FAIL smallest int value"; "$T/ache-minint"; exit 1; }
"$SEED" emit-c "$T/ache-minint6.ache" > "$T/ache-minint6.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-minint6" "$T/ache-minint6.c"
out=$("$T/ache-minint6") || { echo "FAIL smallest int match (rc=$?)"; exit 1; }
[ "$out" = "7" ] || { echo "FAIL smallest int match"; exit 1; }
printf 'fn main() { print(nope) }\n' > "$T/ache-neg1.ache"
printf 'fn f(a: int) -> int { return a }\nfn main() { print(f("s")) }\n' > "$T/ache-neg2.ache"
printf 'fn main() { let xs = [1, "a"] }\n' > "$T/ache-neg3.ache"
printf 'fn main() { continue }\n' > "$T/ache-neg4.ache"
printf 'enum E { A, B(int) }\nfn main() { let e = E.C(1) }\n' > "$T/ache-neg5.ache"
printf 'fn f() { print(1) } fn main() { let x = f() print(x) }\n' > "$T/ache-neg6.ache"
printf 'fn f() -> string { return "s" } fn g(x: int) -> int { return x } fn main() { print(g(f())) }\n' > "$T/ache-neg7.ache"
printf 'fn f(a: int, a: int) -> int { return a } fn main() { print(f(1, 2)) }\n' > "$T/ache-neg8.ache"
printf 'fn main() { print(main()) }\n' > "$T/ache-neg9.ache"
printf 'fn f() { print(1) } fn main() { print(f()) }\n' > "$T/ache-neg10.ache"
printf 'enum E { A, B } fn main() { print(E.A) }\n' > "$T/ache-neg11.ache"
printf 'fn f() { print(1) } let x = f() fn main() { print(1) }\n' > "$T/ache-neg12.ache"
printf 'let x = 1 let x = 2 fn main() { print(x) }\n' > "$T/ache-neg13.ache"
printf 'let print = 1 fn main() { print(1) }\n' > "$T/ache-neg14.ache"
printf 'fn f() -> int { return 1 } let f = 2 fn main() { print(f) }\n' > "$T/ache-neg15.ache"
printf 'let x = nope fn main() { print(x) }\n' > "$T/ache-neg16.ache"
printf 'fn main() { if 1 { print(1) } }\n' > "$T/ache-neg17.ache"
printf 'fn main() { while "s" { break } }\n' > "$T/ache-neg18.ache"
printf 'fn main() { for x in 5 { print(x) } }\n' > "$T/ache-neg19.ache"
printf 'enum S { A } enum C { R } fn f() -> S { return C.R } fn main() { print(1) }\n' > "$T/ache-neg20.ache"
printf 'enum E { A(int), B } fn main() { let e = E.A("s") }\n' > "$T/ache-neg21.ache"
printf 'enum E { A(int), B } fn main() { let e = E.B() }\n' > "$T/ache-neg22.ache"
printf 'fn f() -> int { return 1 } fn main() { let f = 2 print(f()) }\n' > "$T/ache-neg23.ache"
printf 'fn main() { print(!1) }\n' > "$T/ache-neg24.ache"
printf 'fn main() { let x = 1 print(x.y) }\n' > "$T/ache-neg25.ache"
printf 'fn main() { let mut b = true b += true }\n' > "$T/ache-neg26.ache"
printf 'fn main() { eprint([1, 2]) }\n' > "$T/ache-neg27.ache"
printf 'enum S { A } enum C { R } struct P { s: S } fn main() { let p = P(C.R) }\n' > "$T/ache-neg28.ache"
printf 'fn main() { p.x = 1 }\n' > "$T/ache-neg29.ache"
printf 'fn f(a0: int, a1: int, a2: int, a3: int, a4: int, a5: int, a6: int, a7: int, a8: int, a9: int, a10: int, a11: int, a12: int, a13: int, a14: int, a15: int, a16: int, a17: int, a18: int, a19: int) -> int { return a19 } fn main() { print(f(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19)) }\n' > "$T/ache-manyparams.ache"
{ printf 'fn main() { print(1'; i=0; while [ $i -lt 600 ]; do printf '+1'; i=$((i+1)); done; printf ') }\n'; } > "$T/ache-deep.ache"
printf 'enum E { A(int), B } fn main() { let e = E.B print(match e { E.A(v) => v }) }\n' > "$T/ache-neg30.ache"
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
printf 'enum E { A, B } fn main() { let e = E.A print(match e { E.A => 1, E.A => 2, _ => 0 }) }\n' > "$T/ache-neg43.ache"
printf 'fn main() { print(match 1 { x => x, _ => 0 }) }\n' > "$T/ache-neg44.ache"
printf 'fn main() { print(match 1 { "a" => 1, _ => 0 }) }\n' > "$T/ache-neg45.ache"
printf 'fn main() { print(match 1 { 1 => 1, 1 => 2, _ => 0 }) }\n' > "$T/ache-neg46.ache"
printf 'fn f() -> int { return b }\nlet a = f()\nlet b = 42\nfn main() { print(a) }\n' > "$T/ache-neg47.ache"
printf 'fn f(b: int) -> int { return b }\nlet a = f(7)\nlet b = 42\nfn main() { print(a) }\n' > "$T/ache-neg48.ache"
printf 'fn g() -> int { return b }\nfn f() -> int { return g() }\nlet a = f()\nlet b = 42\nfn main() { print(a) }\n' > "$T/ache-neg49.ache"
# nil has no type yet: every context must reject it, seed and Ache alike
printf 'fn f(s: string) -> string { return s } fn main() { print(len(f(nil))) }\n' > "$T/ache-neg50.ache"
printf 'fn main() { let x = nil print(x) }\n' > "$T/ache-neg51.ache"
printf 'let x = nil fn main() { print(x) }\n' > "$T/ache-neg52.ache"
printf 'fn main() { print(nil) }\n' > "$T/ache-neg53.ache"
printf 'fn main() { print(len(nil)) }\n' > "$T/ache-neg54.ache"
printf 'fn main() { let mut s = "a" s += nil print(s) }\n' > "$T/ache-neg55.ache"
printf 'fn main() { let xs = ["a", nil] print(xs[0]) }\n' > "$T/ache-neg56.ache"
printf 'fn f() -> string { return nil } fn main() { print(f()) }\n' > "$T/ache-neg57.ache"
# a range is only a for iterable; a struct cannot contain itself
printf 'fn main() { let x = 1..5 print(x) }\n' > "$T/ache-neg58.ache"
printf 'fn main() { for i in (1..3)..9 { print(i) } }\n' > "$T/ache-neg59.ache"
printf 'struct A { a: A } fn main() { print(1) }\n' > "$T/ache-neg60.ache"
printf 'struct A { b: B } struct B { a: A } fn main() { print(1) }\n' > "$T/ache-neg61.ache"
# a range nested inside the iterable (array literal, call argument)
# is not the iterable itself and must not consume the permission
printf 'fn main() { for i in [1..3] { print(i) } }\n' > "$T/ache-neg62.ache"
printf 'fn f(x: int) -> int { return x } fn main() { for i in [f(1..3)] { print(i) } }\n' > "$T/ache-neg63.ache"
for f in "$T/ache-neg1.ache" "$T/ache-neg2.ache" "$T/ache-neg3.ache" \
         "$T/ache-neg4.ache" "$T/ache-neg5.ache" "$T/ache-neg6.ache" \
         "$T/ache-neg7.ache" "$T/ache-neg8.ache" "$T/ache-neg9.ache" \
         "$T/ache-neg10.ache" "$T/ache-neg11.ache" "$T/ache-neg12.ache" \
         "$T/ache-neg13.ache" "$T/ache-neg14.ache" "$T/ache-neg15.ache" \
         "$T/ache-neg16.ache" "$T/ache-neg17.ache" "$T/ache-neg18.ache" \
         "$T/ache-neg19.ache" "$T/ache-neg20.ache" "$T/ache-neg21.ache" \
         "$T/ache-neg22.ache" "$T/ache-neg23.ache" "$T/ache-neg24.ache" \
         "$T/ache-neg25.ache" "$T/ache-neg26.ache" "$T/ache-neg27.ache" \
         "$T/ache-neg28.ache" "$T/ache-neg29.ache" \
         "$T/ache-manyparams.ache" "$T/ache-deep.ache" "$T/ache-neg30.ache" \
         "$T/ache-neg31.ache" "$T/ache-neg32.ache" "$T/ache-neg33.ache" \
         "$T/ache-neg34.ache" "$T/ache-neg35.ache" "$T/ache-neg36.ache" \
         "$T/ache-neg37.ache" "$T/ache-neg38.ache" "$T/ache-neg39.ache" \
         "$T/ache-neg40.ache" "$T/ache-neg41.ache" "$T/ache-neg42.ache" \
         "$T/ache-neg43.ache" "$T/ache-neg44.ache" "$T/ache-neg45.ache" \
         "$T/ache-neg46.ache" "$T/ache-neg47.ache" "$T/ache-neg48.ache" "$T/ache-neg49.ache" \
         "$T/ache-neg50.ache" "$T/ache-neg51.ache" "$T/ache-neg52.ache" \
         "$T/ache-neg53.ache" "$T/ache-neg54.ache" "$T/ache-neg55.ache" \
         "$T/ache-neg56.ache" "$T/ache-neg57.ache" "$T/ache-neg58.ache" "$T/ache-neg59.ache" \
         "$T/ache-neg60.ache" "$T/ache-neg61.ache" "$T/ache-neg62.ache" \
         "$T/ache-neg63.ache"; do check_diff "$f"; done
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
reject "map_set immutable" 'fn main() { let m = map_new() map_set(m, "k", 1) }'
reject "unknown field" 'struct P { x: int } fn main() { let p = P(1) print(p.zzz) }'
reject "struct field type" 'struct P { x: int } fn main() { let p = P("s") }'
reject "enum identity" 'enum S { A } enum C { R } fn f(s: S) -> int { return 1 } fn main() { print(f(C.R)) }'
reject "match not exhaustive" 'enum E { A(int), B } fn main() { let e = E.B print(match e { E.A(v) => v }) }'
reject "match arm types" 'fn main() { print(match 1 { 1 => 10, _ => "s" }) }'
reject "wildcard not last" 'fn main() { print(match 1 { _ => 1, 1 => 2 }) }'
reject "string ordering" 'fn main() { print("a" <= "b") }'
reject "float bitand" 'fn main() { print(1.5 & 2.5) }'
reject "float compound modulo" 'fn main() { let mut f = 5.5 f %= 2.0 }'
reject "string compound modulo" 'fn main() { let mut s = "a" s %= "b" }'
reject "bool compound modulo" 'fn main() { let mut b = true b %= true }'
reject "compound modulo float rhs" 'fn main() { let mut x = 5 x %= 2.0 }'
reject "if condition" 'fn main() { if 1 { print(1) } }'
reject "missing return" 'fn f() -> int { let x = 1 } fn main() { print(f()) }'
reject "reserved builtin" 'fn map_new() -> int { return 1 } fn main() { print(1) }'
reject "duplicate global" 'let x = 1 let x = 2 fn main() { print(x) }'
reject "global forward reference" 'let a = b let b = 1 fn main() { print(a) }'
reject "void match arm" 'fn main() { let mut xs = [1] match 1 { 1 => push(xs, 42), _ => push(xs, 0) } print(xs[0]) }'
reject "print match arm" 'fn main() { match 1 { 1 => print(42), _ => print(0) } }'
reject "nil argument" 'fn f(s: string) -> string { return s } fn main() { print(f(nil)) }'
reject "nil binding" 'fn main() { let x = nil print(x) }'
reject "int literal range" 'fn main() { print(99999999999999999999999) }'
reject "different enum comparison" 'enum S { A } enum C { A } fn main() { print(S.A == C.A) }'
reject "struct comparison" 'struct P { x: int } fn main() { print(P(1) == P(1)) }'
reject "bool match one arm" 'fn main() { print(match true { true => 1 }) }'
reject "call of literal" 'fn main() { print((1)(2)) }'
reject "call of call result" 'fn f() -> int { return 1 } fn main() { print(f()(2)) }'
reject "lambda" 'fn main() { let f = |x| x + 1 print(f(1)) }'
printf 'fn main() { let f = |x| x + 1 print(f(1)) }\n' > "$T/ache-lambda.ache"
check_diff "$T/ache-lambda.ache"
# a bad call target still checks its arguments first
printf 'fn main() { print((1)(nope)) }\n' > "$T/ache-badcallee.ache"
check_diff "$T/ache-badcallee.ache"
# a bare payload variant pattern would silently drop the payload;
# (_) is the explicit spelling, in seed and self-hosted checker alike
printf 'enum E { A(int), B } fn main() { let e = E.A(7) print(match e { E.A => 1, E.B => 2 }) }\n' > "$T/ache-barepat.ache"
check_diff "$T/ache-barepat.ache"
reject "bare payload pattern" 'enum E { A(int), B } fn main() { let e = E.A(7) print(match e { E.A => 1, E.B => 2 }) }'
# the diagnostic points at the offending arm, not the match, and
# names the (_) spelling
printf 'enum E { A(int), B }\nfn main() {\n    let e = E.A(7)\n    print(match e {\n        E.A => 1,\n        E.B => 2\n    })\n}\n' > "$T/ache-barepat2.ache"
err=$("$SEED" check "$T/ache-barepat2.ache" 2>&1 >/dev/null) || true
case "$err" in
    "error 5:"*"(_) to ignore it: 'A'") ;;
    *) echo "FAIL bare payload diagnostic: $err"; exit 1 ;;
esac
check_diff "$T/ache-barepat2.ache"
printf 'enum E { A(int), B } fn main() { let e = E.A(7) print(match e { E.A(_) => 1, E.B => 2 }) }\n' > "$T/ache-wildpat.ache"
check_diff "$T/ache-wildpat.ache"
# bool match with both arms is exhaustive without a wildcard
printf 'fn main() { print(match true { true => "yes", false => "no" }) print(match false { false => "no", true => "yes" }) }\n' > "$T/ache-boolmatch.ache"
check_diff "$T/ache-boolmatch.ache"
"$SEED" emit-c "$T/ache-boolmatch.ache" > "$T/ache-boolmatch.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-boolmatch" "$T/ache-boolmatch.c"
out=$("$T/ache-boolmatch") || { echo "FAIL bool match exhaustive (rc=$?)"; exit 1; }
[ "$out" = "yes
no" ] || { echo "FAIL bool match exhaustive"; exit 1; }
# a bare expression statement discards its value explicitly, so it
# compiles under -Werror; it is still evaluated (assignment lands,
# and a trapping expression still traps)
printf 'struct P { x: int }\nfn main() { [1, 2] let mut x = 1 1 x P(1) "s" 1.5 true match 1 { 1 => 10, _ => 20 } x = 2 print(x) }\n' > "$T/ache-exprstmt.ache"
"$SEED" emit-c "$T/ache-exprstmt.ache" > "$T/ache-exprstmt.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-exprstmt" "$T/ache-exprstmt.c"
out=$("$T/ache-exprstmt") || { echo "FAIL expression statement (rc=$?)"; exit 1; }
[ "$out" = "2" ] || { echo "FAIL expression statement"; exit 1; }
check_diff "$T/ache-exprstmt.ache"
printf 'fn main() { 1 / 0 print(1) }\n' > "$T/ache-exprtrap.ache"
"$SEED" emit-c "$T/ache-exprtrap.ache" > "$T/ache-exprtrap.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-exprtrap" "$T/ache-exprtrap.c"
expect_fail 1 "expression statement trap ran" "$T/ache-exprtrap" > "$T/ache-exprtrap.out" 2> "$T/ache-exprtrap.err"
grep -q "division by zero" "$T/ache-exprtrap.err" || { echo "FAIL expression statement trap message"; exit 1; }
# shadowing initializer reads the outer binding
printf 'fn main() { let x = 10 if true { let x = x + 1 print(x) } }\n' > "$T/ache-shadow.ache"
"$SEED" emit-c "$T/ache-shadow.ache" > "$T/ache-shadow.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-shadow" "$T/ache-shadow.c"
out=$("$T/ache-shadow") || { echo "FAIL shadow initializer (rc=$?)"; exit 1; }
[ "$out" = "11" ] || { echo "FAIL shadow initializer"; exit 1; }
# a shadowing declaration must not collide with a literal x_1 name
printf 'enum E { A(int), B }\nlet mut x = 100\nlet mut x_1 = 200\nfn main() { print(match E.A(7) { E.A(x) => x + x_1, E.B => 0 }) }\n' > "$T/ache-shadowcoll1.ache"
"$SEED" emit-c "$T/ache-shadowcoll1.ache" > "$T/ache-shadowcoll1.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-shadowcoll1" "$T/ache-shadowcoll1.c"
out=$("$T/ache-shadowcoll1") || { echo "FAIL shadow collision match binder (rc=$?)"; exit 1; }
[ "$out" = "207" ] || { echo "FAIL shadow collision match binder"; exit 1; }
printf 'fn main() { let x_1 = 10 let x = 1 if true { let x = 2 print(x + x_1) } }\n' > "$T/ache-shadowcoll2.ache"
"$SEED" emit-c "$T/ache-shadowcoll2.ache" > "$T/ache-shadowcoll2.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-shadowcoll2" "$T/ache-shadowcoll2.c"
out=$("$T/ache-shadowcoll2") || { echo "FAIL shadow collision local (rc=$?)"; exit 1; }
[ "$out" = "12" ] || { echo "FAIL shadow collision local"; exit 1; }
printf 'fn main() { let x = 1 if true { let x = 2 let x_1 = 10 print(x + x_1) } }\n' > "$T/ache-shadowcoll3.ache"
"$SEED" emit-c "$T/ache-shadowcoll3.ache" > "$T/ache-shadowcoll3.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-shadowcoll3" "$T/ache-shadowcoll3.c"
out=$("$T/ache-shadowcoll3") || { echo "FAIL shadow collision reverse order (rc=$?)"; exit 1; }
[ "$out" = "12" ] || { echo "FAIL shadow collision reverse order"; exit 1; }
# emit-c failure leaves stdout empty
printf 'struct Node { next: Node }\nfn main() { print(1) }\n' > "$T/ache-cyclic.ache"
expect_fail 1 "cyclic struct accepted" "$SEED" emit-c "$T/ache-cyclic.ache" > "$T/ache-cyclic.out" 2>/dev/null
[ ! -s "$T/ache-cyclic.out" ] || { echo "FAIL emit-c wrote partial output"; exit 1; }
# runtime traps: missing map key and out-of-range chr compile clean and trap
printf 'fn main() { let mut m = map_new() print(map_get(m, "nope")) }\n' > "$T/ache-mapmiss.ache"
"$SEED" emit-c "$T/ache-mapmiss.ache" > "$T/ache-mapmiss.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-mapmiss" "$T/ache-mapmiss.c"
expect_fail 1 "map_get missing key" "$T/ache-mapmiss" 2>/dev/null
# map_get_or is map_get with a fallback instead of the missing-key
# trap, in one probe: a stored 0 still beats the default, counting
# needs no map_has/map_get pair, and an immutable map can be read.
printf 'fn main() { let mut counts = map_new() print(map_get_or(counts, "ache", 7)) map_set(counts, "ache", 0) print(map_get_or(counts, "ache", 7)) print(map_get_or(counts, "blood", -1)) let words = ["ache", "blood", "ache", "ache", "blood"] for w in words { map_set(counts, w, map_get_or(counts, w, 0) + 1) } print(map_get(counts, "ache")) print(map_get(counts, "blood")) print(map_len(counts)) let frozen = counts print(map_get_or(frozen, "ache", 9)) print(map_get_or(frozen, "nope", 9)) }\n' > "$T/ache-mapgetor.ache"
"$SEED" emit-c "$T/ache-mapgetor.ache" > "$T/ache-mapgetor.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-mapgetor" "$T/ache-mapgetor.c"
[ "$("$T/ache-mapgetor")" = "7
0
-1
3
2
2
3
9" ] || { echo "FAIL map_get_or"; "$T/ache-mapgetor"; exit 1; }
check_diff "$T/ache-mapgetor.ache"
emit_diff "$T/ache-mapgetor.ache"
reject "map_get_or map type" 'fn main() { print(map_get_or(1, "k", 0)) }'
check_diff "$T/ache-reject.ache"
reject "map_get_or key type" 'fn main() { let m = map_new() print(map_get_or(m, 1, 0)) }'
check_diff "$T/ache-reject.ache"
reject "map_get_or default type" 'fn main() { let m = map_new() print(map_get_or(m, "k", "x")) }'
check_diff "$T/ache-reject.ache"
reject "map_get_or arity" 'fn main() { let m = map_new() print(map_get_or(m, "k")) }'
check_diff "$T/ache-reject.ache"
reject "map_get_or redefinition" 'fn map_get_or(m: int) -> int { return m } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "let shadows map_get_or" 'fn main() { let map_get_or = 1 print(map_get_or) }'
check_diff "$T/ache-reject.ache"
# chr(0) traps too: strings cannot hold NUL, so it must not silently
# become the empty string (same rule as read_file/read_line above).
for bad_chr in 0 256 -1; do
    printf 'fn main() { print(len(chr(%s))) }\n' "$bad_chr" > "$T/ache-chr.ache"
    "$SEED" emit-c "$T/ache-chr.ache" > "$T/ache-chr.c"
    cc -O2 -Wall -Wextra -Werror -o "$T/ache-chr" "$T/ache-chr.c"
    rc=0; err=$("$T/ache-chr" 2>&1 >/dev/null) || rc=$?
    [ $rc -eq 1 ] && [ "$err" = "chr out of range" ] || { echo "FAIL chr($bad_chr) rc=$rc err=$err"; exit 1; }
done
printf 'fn main() { print(len(chr(1))) print(len(chr(255))) }\n' > "$T/ache-chr.ache"
"$SEED" emit-c "$T/ache-chr.ache" > "$T/ache-chr.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-chr" "$T/ache-chr.c"
out=$("$T/ache-chr") || { echo "FAIL chr bounds (rc=$?)"; exit 1; }
[ "$out" = "1
1" ] || { echo "FAIL chr bounds"; exit 1; }
# deep non-tail recursion traps with a diagnostic instead of SIGSEGV;
# moderate recursion still runs (the guard is not a depth limit)
printf 'fn f(n: int) -> int { if n == 0 { return 0 } return f(n - 1) + len(str(n)) }\nfn main() { print(f(500000)) }\n' > "$T/ache-deep.ache"
"$SEED" emit-c "$T/ache-deep.ache" > "$T/ache-deep.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-deep" "$T/ache-deep.c"
rc=0; err=$($TO "$T/ache-deep" 2>&1 >/dev/null) || rc=$?
[ $rc -eq 1 ] && [ "$err" = "stack overflow" ] || { echo "FAIL deep recursion rc=$rc err=$err"; exit 1; }
printf 'fn f(n: int) -> int { if n == 0 { return 0 } return f(n - 1) + 1 }\nfn main() { print(f(10000)) }\n' > "$T/ache-deep.ache"
"$SEED" emit-c "$T/ache-deep.ache" > "$T/ache-deep.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-deep" "$T/ache-deep.c"
out=$("$T/ache-deep") || { echo "FAIL moderate recursion (rc=$?)"; exit 1; }
[ "$out" = "10000" ] || { echo "FAIL moderate recursion"; exit 1; }
# out of memory is its own diagnostic: every prelude allocation is
# checked, so a failed malloc/realloc/calloc exits 1 with "out of
# memory" instead of segfaulting into the stack-overflow handler.
# ulimit -v is only enforced on Linux; elsewhere skip the run (the
# routing greps still pin all three wrappers into the prelude).
printf 'fn main() { let mut s = "x" let mut i = 0 while i < 40 { s = s + s i = i + 1 } print(len(s)) }\n' > "$T/ache-oom.ache"
"$SEED" emit-c "$T/ache-oom.ache" > "$T/ache-oom.c"
grep -qx '#define malloc ache_xmalloc' "$T/ache-oom.c" || { echo "FAIL malloc not routed to checked wrapper"; exit 1; }
grep -qx '#define calloc ache_xcalloc' "$T/ache-oom.c" || { echo "FAIL calloc not routed to checked wrapper"; exit 1; }
grep -qx '#define realloc ache_xrealloc' "$T/ache-oom.c" || { echo "FAIL realloc not routed to checked wrapper"; exit 1; }
cc -O2 -Wall -Wextra -Werror -o "$T/ache-oom" "$T/ache-oom.c"
if [ "$(uname -s)" = "Linux" ]; then
    rc=0; err=$( (ulimit -v 65536; exec $TO "$T/ache-oom") 2>&1 >/dev/null ) || rc=$?
    [ $rc -eq 1 ] && [ "$err" = "out of memory" ] || { echo "FAIL oom rc=$rc err=$err"; exit 1; }
    # the seed compiler itself is under the same rule: checking a
    # huge file under a tight address-space limit exits 1 with a
    # diagnostic, never a bare segfault
    awk 'BEGIN{print "fn main() {"; for(i=0;i<500000;i++) print "print(1)"; print "}"}' > "$T/ache-big.ache"
    rc=0; err=$( (ulimit -v 32768; exec $TO "$SEED" check "$T/ache-big.ache") 2>&1 >/dev/null ) || rc=$?
    [ $rc -eq 1 ] && [ "$err" = "error: out of memory" ] || { echo "FAIL seed oom rc=$rc err=$err"; exit 1; }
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
printf 'fn main() { print(1) }\n' > "$T/ache-ovf.ache"
"$SEED" emit-c "$T/ache-ovf.ache" > "$T/ache-ovf.c"
cat > "$T/ache-ovf-head.c" <<'EOF'
#include <stdio.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdarg.h>
#include <string.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <time.h>
#include <errno.h>
#include <signal.h>
#include <unistd.h>
#include <dirent.h>
#include <fcntl.h>
static const char *ovf_s1, *ovf_s2;
static size_t ovf_n1, ovf_n2;
static size_t ovf_fake_strlen(const char* s) {
  if (s == ovf_s1) return ovf_n1;
  if (s == ovf_s2) return ovf_n2;
  size_t n = 0; while (s[n]) n++; return n;
}
#define strlen ovf_fake_strlen
EOF
cat > "$T/ache-ovf-tail.c" <<'EOF'
#undef strlen
int main(int argc, char** argv) {
  /* referenced, not installed: a pre-fix segfault must stay a
     crash (139), not become the guard's rc-1 diagnostic */
  (void)argc; (void)ache_install_stack_guard;
  switch (argv[1][0]) {
  case 'c':  /* strcat left huge: (SIZE_MAX-4)+8+1 wraps to 4 */
    ovf_s1 = "a"; ovf_n1 = SIZE_MAX - 4;
    ovf_s2 = "b"; ovf_n2 = 8;
    printf("no trap %zu\n", strlen(ache_strcat(ovf_s1, ovf_s2))); break;
  case 'C':  /* strcat right = SIZE_MAX */
    ovf_s1 = "a"; ovf_n1 = 8;
    ovf_s2 = "b"; ovf_n2 = SIZE_MAX;
    printf("no trap %zu\n", strlen(ache_strcat(ovf_s1, ovf_s2))); break;
  case 'j': {  /* join aliased huge elements */
    ovf_s1 = "x"; ovf_n1 = SIZE_MAX / 2 + 2;
    int64_t data[2] = { (int64_t)(uintptr_t)ovf_s1, (int64_t)(uintptr_t)ovf_s1 };
    AcheArray a = { data, 2, 2 };
    printf("no trap %zu\n", strlen(ache_join(&a, "-"))); break; }
  case 'J': {  /* join huge separator: wrapped total is 1 */
    ovf_s1 = "-"; ovf_n1 = SIZE_MAX / 2;
    int64_t data[2] = { (int64_t)(uintptr_t)"x", (int64_t)(uintptr_t)"y" };
    AcheArray a = { data, 2, 2 };
    printf("no trap %zu\n", strlen(ache_join(&a, ovf_s1))); break; }
  case 'p':  /* path_join right huge; left stays real because
                the trim loop dereferences a[an-1] */
    ovf_s2 = "b"; ovf_n2 = SIZE_MAX - 1;
    printf("no trap %zu\n", strlen(ache_path_join("a", ovf_s2))); break;
  default:   /* real lengths still work through the fake strlen */
    printf("%s|%s\n", ache_strcat("ab", "cd"), ache_path_join("a", "b"));
  }
  return 0;
}
EOF
{ cat "$T/ache-ovf-head.c"
  grep -v '^#include' "$T/ache-ovf.c" | sed '/^int main(int argc/,$d'
  cat "$T/ache-ovf-tail.c"
} > "$T/ache-ovf-harness.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-ovf-harness" "$T/ache-ovf-harness.c"
out=$("$T/ache-ovf-harness" n) || { echo "FAIL ovf harness sanity (rc=$?)"; exit 1; }
[ "$out" = "abcd|a/b" ] || { echo "FAIL ovf harness sanity"; exit 1; }
for mode in c C j J p; do
    case $mode in
      c|C) want="strcat: result too large" ;;
      j|J) want="join: result too large" ;;
      p) want="path_join: result too large" ;;
    esac
    rc=0; $TO "$T/ache-ovf-harness" $mode > "$T/ache-ovf.out" 2> "$T/ache-ovf.err" || rc=$?
    [ $rc -eq 1 ] && [ ! -s "$T/ache-ovf.out" ] && grep -qx "$want" "$T/ache-ovf.err" || { echo "FAIL ovf mode $mode rc=$rc err=$(cat "$T/ache-ovf.err")"; exit 1; }
done
# read_file loops instead of fseek/ftell: pipes and /proc work,
# a directory is an error, not an empty string
printf 'fn main() { print(read_file("/dev/stdin")) }\n' > "$T/ache-rfpipe.ache"
"$SEED" emit-c "$T/ache-rfpipe.ache" > "$T/ache-rfpipe.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-rfpipe" "$T/ache-rfpipe.c"
out=$(printf hello | "$T/ache-rfpipe") || { echo "FAIL read_file pipe (rc=$?)"; exit 1; }
[ "$out" = "hello" ] || { echo "FAIL read_file pipe"; exit 1; }
out=$(head -c 200000 /dev/zero | tr '\0' x | "$T/ache-rfpipe" | wc -c) || { echo "FAIL read_file big pipe (rc=$?)"; exit 1; }
[ "$out" = "200001" ] || { echo "FAIL read_file big pipe"; exit 1; }
printf 'fn main() { print(len(read_file("/proc/version")) > 0) }\n' > "$T/ache-rfproc.ache"
"$SEED" emit-c "$T/ache-rfproc.ache" > "$T/ache-rfproc.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-rfproc" "$T/ache-rfproc.c"
out=$("$T/ache-rfproc") || { echo "FAIL read_file /proc (rc=$?)"; exit 1; }
[ "$out" = "1" ] || { echo "FAIL read_file /proc"; exit 1; }
printf 'fn main() { print(len(read_file("/tmp"))) }\n' > "$T/ache-rfdir.ache"
"$SEED" emit-c "$T/ache-rfdir.ache" > "$T/ache-rfdir.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-rfdir" "$T/ache-rfdir.c"
expect_fail 2 "read_file directory" "$T/ache-rfdir" 2>/dev/null
# read_file/read_stdin across the chunk and presize boundaries:
# empty, just under/at/over the first buffer and the 64KB chunk,
# and a file large enough to take the stat presize path
printf 'fn main() { print(len(read_file(arg(1)))) print(len(read_stdin())) }\n' > "$T/ache-readbig.ache"
"$SEED" emit-c "$T/ache-readbig.ache" > "$T/ache-readbig.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-readbig" "$T/ache-readbig.c"
for n in 0 1 8191 8192 65535 65536 65537 200000; do
    head -c "$n" /dev/zero | tr '\0' y > "$T/ache-readbig.bin"
    [ "$("$T/ache-readbig" "$T/ache-readbig.bin" < "$T/ache-readbig.bin")" = "$n
$n" ] || { echo "FAIL read_file/read_stdin size $n"; exit 1; }
done
check_diff "$T/ache-readbig.ache"
emit_diff "$T/ache-readbig.ache"
# IO failures exit 2 everywhere: a generated program trapping in
# read_file/list_dir/read_line/read_stdin, the seed CLI, and the
# self-hosted tools (which read their input through read_file)
# must agree, or scripts cannot tell a missing file from a
# source error. NUL input stays 1: that is bad content, not IO.
printf 'fn main() { print(read_file("'"$T"'/ache-no-such-file-xyz")) }\n' > "$T/ache-rfmiss.ache"
"$SEED" emit-c "$T/ache-rfmiss.ache" > "$T/ache-rfmiss.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-rfmiss" "$T/ache-rfmiss.c"
expect_fail 2 "read_file missing" "$T/ache-rfmiss" 2>/dev/null
expect_fail 2 "seed lex missing" "$SEED" lex "$T/ache-no-such-file-xyz" 2>/dev/null
expect_fail 2 "self-hosted lex missing" "$T/ache-lex" "$T/ache-no-such-file-xyz" 2>/dev/null
printf 'fn main() { print(1) }\n' | "$SEED" check /dev/stdin > /dev/null || { echo "FAIL seed check pipe"; exit 1; }
expect_fail 2 "seed check directory" "$SEED" check /tmp 2>/dev/null
# leading-zero literals are decimal, unused params compile, print is void
printf 'fn f(a: int) -> int { return 010 } fn main() { print(f(2)) }\n' > "$T/ache-octal.ache"
"$SEED" emit-c "$T/ache-octal.ache" > "$T/ache-octal.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-octal" "$T/ache-octal.c"
out=$("$T/ache-octal") || { echo "FAIL leading zero literal (rc=$?)"; exit 1; }
[ "$out" = "10" ] || { echo "FAIL leading zero literal"; exit 1; }
printf 'fn main() { let x = print(1) print(x) }\n' > "$T/ache-printvoid.ache"
expect_fail 1 "print bound as value" "$SEED" check "$T/ache-printvoid.ache" 2>/dev/null
# returning a void call is a statement; bare/void return in main exits 0
printf 'fn f() { return print(1) } fn main() { f() return print(2) }\n' > "$T/ache-retvoid.ache"
"$SEED" emit-c "$T/ache-retvoid.ache" > "$T/ache-retvoid.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-retvoid" "$T/ache-retvoid.c"
out=$("$T/ache-retvoid") || { echo "FAIL return void call (rc=$?)"; exit 1; }
[ "$out" = "1
2" ] || { echo "FAIL return void call"; exit 1; }
printf 'fn main() { print(1) return }\n' > "$T/ache-retbare.ache"
"$SEED" emit-c "$T/ache-retbare.ache" > "$T/ache-retbare.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-retbare" "$T/ache-retbare.c"
"$T/ache-retbare" > /dev/null || { echo "FAIL bare return in main"; exit 1; }
# field type comes from the owner struct, not the first same-named field;
# a local may shadow an enum name
printf 'struct Other { v: int } struct Inner { v: string } struct Outer { inner: Inner } fn f() -> Inner { return Inner("s") } fn main() { let o = Outer(Inner("t")) print(o.inner.v) print(f().v) }\n' > "$T/ache-fieldowner.ache"
"$SEED" emit-c "$T/ache-fieldowner.ache" > "$T/ache-fieldowner.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-fieldowner" "$T/ache-fieldowner.c"
out=$("$T/ache-fieldowner") || { echo "FAIL field owner type (rc=$?)"; exit 1; }
[ "$out" = "t
s" ] || { echo "FAIL field owner type"; exit 1; }
printf 'struct Q { x: int } struct P { x: string } fn f() -> P { return P("s") } fn g(v: int) -> int { return v } fn main() { print(g(f().x)) }\n' > "$T/ache-fieldowner-neg.ache"
check_diff "$T/ache-fieldowner-neg.ache"
printf 'struct P { x: int } enum E { A, B } fn main() { let E = P(7) print(E.x) }\n' > "$T/ache-enumshadow.ache"
"$SEED" emit-c "$T/ache-enumshadow.ache" > "$T/ache-enumshadow.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-enumshadow" "$T/ache-enumshadow.c"
out=$("$T/ache-enumshadow") || { echo "FAIL enum name shadowed by local (rc=$?)"; exit 1; }
[ "$out" = "7" ] || { echo "FAIL enum name shadowed by local"; exit 1; }
# a variable may share its type's name; generated C must still compile
printf 'enum E { A, B } fn f(E: E) -> int { return match E { E.A => 1, E.B => 2 } } fn main() { let E = E.B print(f(E)) print(match E { E.A => 10, E.B => 20 }) }\n' > "$T/ache-typename.ache"
"$SEED" emit-c "$T/ache-typename.ache" > "$T/ache-typename.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-typename" "$T/ache-typename.c"
out=$("$T/ache-typename") || { echo "FAIL variable named as its type (rc=$?)"; exit 1; }
[ "$out" = "2
20" ] || { echo "FAIL variable named as its type"; exit 1; }
printf 'enum E { A, B } fn main() { for E in 0..match E.B { E.A => 1, E.B => 2 } { print(E) } }\n' > "$T/ache-forshadow.ache"
"$SEED" emit-c "$T/ache-forshadow.ache" > "$T/ache-forshadow.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-forshadow" "$T/ache-forshadow.c"
out=$("$T/ache-forshadow") || { echo "FAIL loop variable shadows enum in bound (rc=$?)"; exit 1; }
[ "$out" = "0
1" ] || { echo "FAIL loop variable shadows enum in bound"; exit 1; }
# emitter written in Ache: output must match the seed emit-c byte for
# byte (stdout, stderr and exit code) on every fixture below
printf 'fn add(a: int, b: int) -> int { return a + b }\nfn greet(name: string) -> string { return "hi " + name }\nfn ratio(x: float) -> float { return x / 2.0 }\nfn neg(b: bool) -> bool { return !b }\nfn main() { print(add(1_000, 010)) print(greet("ache")) print(ratio(3.0)) print(neg(true)) print("a" == "a") print("a" != "b") print(7 %% 3) print(1 << 4) print(256 >> 2) print(-5) print(len("hello")) eprint(true) eprint(1.5) print(str(42) + chr(33)) }\n' > "$T/ache-emit1.ache"
emit_diff "$T/ache-emit1.ache"
printf 'fn f() { return print(1) } fn main() { f() return print(2) }\n' > "$T/ache-emit2.ache"
emit_diff "$T/ache-emit2.ache"
for f in examples/*.ache examples/vision/hello.ache compiler/*.ache; do emit_diff "$f"; done
emit_diff "$T/ache-cyclic.ache"
emit_diff "$T/ache-neg50.ache"
emit_diff "$T/ache-shadowcoll1.ache"
emit_diff "$T/ache-shadowcoll2.ache"
emit_diff "$T/ache-shadowcoll3.ache"
# the shadowing fixtures above the emitter build only ever ran the
# seed; diff them too, plus a name shadowed by a different type and
# used again after the block, so a stale per-node type cannot hide
for f in "$T/ache-shadow.ache" "$T/ache-fieldowner.ache" "$T/ache-enumshadow.ache" "$T/ache-typename.ache" "$T/ache-forshadow.ache"; do check_diff "$f"; emit_diff "$f"; done
printf 'let x = 1\nfn main() { if true { let x = "s" print(x + "!") } print(x + 1) for x in ["a"] { print(x + "b") } print(x + 2) }\n' > "$T/ache-shadowty.ache"
check_diff "$T/ache-shadowty.ache"
emit_diff "$T/ache-shadowty.ache"
printf 'fn main() { let mut xs = [1] match 1 { 1 => push(xs, 42), _ => push(xs, 0) } print(xs[0]) }\n' > "$T/ache-voidarm.ache"
check_diff "$T/ache-voidarm.ache"
emit_diff "$T/ache-voidarm.ache"
emit_diff "$T/ache-boolmatch.ache"
emit_diff "$T/ache-badcallee.ache"
emit_diff "$T/ache-lambda.ache"
emit_diff "$T/ache-exprstmt.ache"
emit_diff "$T/ache-exprtrap.ache"
check_diff "$T/ache-badesc.ache"
emit_diff "$T/ache-badesc.ache"
emit_diff "$T/ache-escapes.ache"
# the checker and emitter mirrors scan CR line endings the same way
for f in crcomment cronly crlf crdiag crstring; do
    check_diff "$T/ache-"$f.ache
    emit_diff "$T/ache-"$f.ache
done
# stage 2: the Ache-written emitter, compiled from its own output,
# emits byte-identical C for itself again
"$T/ache-emit" compiler/emit.ache > "$T/ache-stage2.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-emit2" "$T/ache-stage2.c"
"$T/ache-emit2" compiler/emit.ache > "$T/ache-stage3.c"
diff "$T/ache-stage2.c" "$T/ache-stage3.c"
# a long call chain from a global initializer is not deep nesting
{ i=0; while [ $i -lt 199 ]; do echo "fn f$i() -> int { return f$((i+1))() }"; i=$((i+1)); done
  echo 'fn f199() -> int { return 42 }'; echo 'let a = f0()'; echo 'fn main() { print(a) }'; } > "$T/ache-chain.ache"
check_diff "$T/ache-chain.ache"
emit_diff "$T/ache-chain.ache"
# the initializer walk stacks scopes per call frame: a callee's locals
# must not overwrite the caller's, or a parameter shadowing a later
# global is forgotten (false error) and a callee local named like a
# later global hides a real use-before-initialization (missed error)
printf 'fn f() -> int { let q = 2 return q }\nfn g(later: int) -> int { let t = f() return later + t }\nlet a = g(5)\nlet later = 10\nfn main() { print(a) }\n' > "$T/ache-initframe1.ache"
"$SEED" check "$T/ache-initframe1.ache" > /dev/null || { echo "FAIL init frame shadow"; exit 1; }
check_diff "$T/ache-initframe1.ache"
emit_diff "$T/ache-initframe1.ache"
printf 'fn f() -> int { let later = 2 return later }\nfn g(p: int) -> int { let t = f() return later + t + p }\nlet a = g(1)\nlet later = 10\nfn main() { print(a) }\n' > "$T/ache-initframe2.ache"
expect_fail 1 "init frame hides uninitialized global" "$SEED" check "$T/ache-initframe2.ache" 2>/dev/null
check_diff "$T/ache-initframe2.ache"
emit_diff "$T/ache-initframe2.ache"
# a lambda reachable from a global initializer is rejected as
# unsupported, not misreported by the initializer walk: its
# parameter shadowing a later global is a binder, not a use
# before initialization
printf 'fn g() -> int { let f = |later| later + 1 return f(5) }\nlet a = g()\nlet later = 10\nfn main() { print(a) }\n' > "$T/ache-initlambda.ache"
rc=0; "$SEED" check "$T/ache-initlambda.ache" 2> "$T/ache-initlambda.err" || rc=$?
[ $rc -eq 1 ] && grep -q "lambda not supported yet" "$T/ache-initlambda.err" || { echo "FAIL init lambda diagnostic rc=$rc"; cat "$T/ache-initlambda.err"; exit 1; }
check_diff "$T/ache-initlambda.ache"
emit_diff "$T/ache-initlambda.ache"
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
printf 'let mut x = 0\nfn hi() -> int { x = 5 return 3 }\nfn main() { for i in x..hi() { print(i) } print(x) }\n' > "$T/ache-rangeorder.ache"
"$SEED" emit-c "$T/ache-rangeorder.ache" > "$T/ache-rangeorder.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-rangeorder" "$T/ache-rangeorder.c"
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
check_diff "$T/ache-pushtemp.ache"
emit_diff "$T/ache-pushtemp.ache"
printf 'fn main() { push(split("a,b", ","), "c") }\n' > "$T/ache-pushsplit.ache"
expect_fail 1 "push to call result accepted" "$SEED" check "$T/ache-pushsplit.ache" 2>/dev/null
check_diff "$T/ache-pushsplit.ache"
emit_diff "$T/ache-pushsplit.ache"
printf 'fn main() { map_set(map_new(), "k", 1) }\n' > "$T/ache-mapsettemp.ache"
expect_fail 1 "map_set on temporary accepted" "$SEED" check "$T/ache-mapsettemp.ache" 2>/dev/null
check_diff "$T/ache-mapsettemp.ache"
emit_diff "$T/ache-mapsettemp.ache"
# ? and ?. parse (so the tokens keep their meaning reserved) but
# Option/Result are not in yet: check rejects them with a directed
# message instead of passing and dying in codegen
printf 'fn f() -> int { return 1 }\nfn main() { print(f()?) }\n' > "$T/ache-tryop.ache"
expect_fail 1 "? accepted by check" "$SEED" check "$T/ache-tryop.ache" 2>/dev/null
check_diff "$T/ache-tryop.ache"
emit_diff "$T/ache-tryop.ache"
printf 'struct P { x: int }\nfn main() { let p = P(1) print(p?.x) }\n' > "$T/ache-optchain.ache"
"$SEED" parse "$T/ache-optchain.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-optchain.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
grep -qF '(try ?.' "$T/ache-seed.ast" || { echo "FAIL ?. not kept on try node"; exit 1; }
expect_fail 1 "?. accepted by check" "$SEED" check "$T/ache-optchain.ache" 2>/dev/null
check_diff "$T/ache-optchain.ache"
emit_diff "$T/ache-optchain.ache"
# compound assignment evaluates its target exactly once, before the
# right side: the index function runs once and the element it named
# is the element updated
printf 'let mut n = 0\nfn idx() -> int { n = n + 1 return n }\nfn main() { let mut xs = [10, 20, 30] xs[idx()] += 100 print(xs[0]) print(xs[1]) print(xs[2]) print(n) }\n' > "$T/ache-cmpidx.ache"
"$SEED" emit-c "$T/ache-cmpidx.ache" > "$T/ache-cmpidx.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-cmpidx" "$T/ache-cmpidx.c"
out=$("$T/ache-cmpidx") || { echo "FAIL compound index assignment (rc=$?)"; exit 1; }
[ "$out" = "10
120
30
1" ] || { echo "FAIL compound index assignment"; exit 1; }
emit_diff "$T/ache-cmpidx.ache"
# the target is read before the right side runs, for fields too
printf 'struct G { s: int, f: float, t: string }\nlet mut g = G(10, 1.5, "a")\nfn bump() -> int { g.s = 99 return 1 }\nfn main() { g.s += bump() print(g.s) g.f += 2.5 print(g.f) g.t += "b" print(g.t) let mut ss = ["x", "y"] ss[1] += "z" print(ss[1]) }\n' > "$T/ache-cmpfield.ache"
"$SEED" emit-c "$T/ache-cmpfield.ache" > "$T/ache-cmpfield.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-cmpfield" "$T/ache-cmpfield.c"
out=$("$T/ache-cmpfield") || { echo "FAIL compound field assignment (rc=$?)"; exit 1; }
[ "$out" = "11
4.0
ab
yz" ] || { echo "FAIL compound field assignment"; exit 1; }
emit_diff "$T/ache-cmpfield.ache"
# an indexed compound target is also read before the right side runs,
# even when the right side rewrites that same element
printf 'let mut xs = [10, 20]\nlet mut ss = ["a", "b"]\nfn bump() -> int { xs[0] = 99 return 1 }\nfn bumps() -> string { ss[0] = "z" return "b" }\nfn main() { xs[0] += bump() print(xs[0]) ss[0] += bumps() print(ss[0]) }\n' > "$T/ache-cmpread.ache"
"$SEED" emit-c "$T/ache-cmpread.ache" > "$T/ache-cmpread.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-cmpread" "$T/ache-cmpread.c"
out=$("$T/ache-cmpread") || { echo "FAIL compound index read order (rc=$?)"; exit 1; }
[ "$out" = "11
ab" ] || { echo "FAIL compound index read order"; exit 1; }
emit_diff "$T/ache-cmpread.ache"
# %= completes the arithmetic compound assignments: int-only like
# binary %, same ache_mod trap, target read before the right side
printf 'struct G { s: int }\nlet mut g = G(29)\nlet mut n = 0\nfn idx() -> int { n = n + 1 return n }\nfn main() { let mut x = 17 x %%= 5 print(x) print(x %%= 1) let mut y = 0 - 17 y %%= 5 print(y) g.s %%= 7 print(g.s) let mut xs = [10, 23, 30] xs[idx()] %%= 6 print(xs[0]) print(xs[1]) print(xs[2]) print(n) let mut m = 0 - 9223372036854775807 - 1 m %%= 0 - 1 print(m) }\n' > "$T/ache-cmpmod.ache"
"$SEED" emit-c "$T/ache-cmpmod.ache" > "$T/ache-cmpmod.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-cmpmod" "$T/ache-cmpmod.c"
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
check_diff "$T/ache-cmpmod.ache"
emit_diff "$T/ache-cmpmod.ache"
printf 'fn main() { let mut x = 5 x %%= 0 print(x) }\n' > "$T/ache-cmpmod0.ache"
"$SEED" emit-c "$T/ache-cmpmod0.ache" > "$T/ache-cmpmod0.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-cmpmod0" "$T/ache-cmpmod0.c"
rc=0; "$T/ache-cmpmod0" > "$T/ache-cmpmod0.out" 2> "$T/ache-cmpmod0.err" || rc=$?
[ $rc -eq 1 ] && [ ! -s "$T/ache-cmpmod0.out" ] && grep -q "division by zero" "$T/ache-cmpmod0.err" || { echo "FAIL compound modulo zero trap rc=$rc"; exit 1; }
printf 'fn main() { let mut f = 5.5 f %%= 2.0 print(f) }\n' > "$T/ache-cmpmodfloat.ache"
rc=0; "$SEED" check "$T/ache-cmpmodfloat.ache" 2> "$T/ache-cmpmodfloat.err" || rc=$?
[ $rc -eq 1 ] && grep -qF "operator needs int operands: '%='" "$T/ache-cmpmodfloat.err" || { echo "FAIL float compound modulo rc=$rc"; exit 1; }
check_diff "$T/ache-cmpmodfloat.ache"
emit_diff "$T/ache-cmpmodfloat.ache"
printf 'fn main() { let mut s = "a" s %%= "b" }\n' > "$T/ache-cmpmodstr.ache"
check_diff "$T/ache-cmpmodstr.ache"
emit_diff "$T/ache-cmpmodstr.ache"
# an assignment expression has the type of its target, not always int
printf 'enum E { A(string), B }\nfn main() { let mut s = "a" print(s = "b") print(s += "c") let mut f = 1.5 print(f = 2.5) let mut b = true print(b = false) let mut xs = [1, 2] print(xs[1] += 10) let e = E.A(s = "z") print(match e { E.A(v) => v, E.B => "x" }) }\n' > "$T/ache-assigntype.ache"
"$SEED" emit-c "$T/ache-assigntype.ache" > "$T/ache-assigntype.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-assigntype" "$T/ache-assigntype.c"
out=$("$T/ache-assigntype") || { echo "FAIL assignment expression type (rc=$?)"; exit 1; }
[ "$out" = "b
bc
2.5
0
12
z" ] || { echo "FAIL assignment expression type"; exit 1; }
check_diff "$T/ache-assigntype.ache"
emit_diff "$T/ache-assigntype.ache"
# plain indexed assignment is an expression too: it yields the stored
# value (int and string), it is not a void statement
printf 'fn main() { let mut xs = [1, 2] print(xs[0] = 9) print((xs[1] = 8) + 1) let mut ss = ["a"] print(ss[0] = "z") print((ss[0] = "y") + "!") print(xs[0]) print(ss[0]) }\n' > "$T/ache-assignidx.ache"
"$SEED" emit-c "$T/ache-assignidx.ache" > "$T/ache-assignidx.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-assignidx" "$T/ache-assignidx.c"
out=$("$T/ache-assignidx") || { echo "FAIL indexed assignment expression value (rc=$?)"; exit 1; }
[ "$out" = "9
9
z
y!
9
y" ] || { echo "FAIL indexed assignment expression value"; exit 1; }
check_diff "$T/ache-assignidx.ache"
emit_diff "$T/ache-assignidx.ache"
printf 'enum E { A, B } fn main() { let mut e = E.A print(e = E.B) }\n' > "$T/ache-assignenum.ache"
expect_fail 1 "print enum assignment accepted" "$SEED" check "$T/ache-assignenum.ache" 2>/dev/null
check_diff "$T/ache-assignenum.ache"
# negative literal patterns work, and duplicate arms are caught by
# value, not spelling: 01 is 1, 1_0 is 10, -0 is 0, 1.50 is 1.5
printf 'fn main() { let x = 0 - 2 print(match x { -2 => "neg2", -1 => "neg1", 0 => "zero", _ => "other" }) let f = 0.0 - 1.5 print(match f { -1.5 => "negf", 1.5 => "posf", _ => "other" }) print(match 3 { 01 => "a", 2 => "b", _ => "c" }) }\n' > "$T/ache-negpat.ache"
"$SEED" emit-c "$T/ache-negpat.ache" > "$T/ache-negpat.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-negpat" "$T/ache-negpat.c"
out=$("$T/ache-negpat") || { echo "FAIL negative match pattern (rc=$?)"; exit 1; }
[ "$out" = "neg2
negf
c" ] || { echo "FAIL negative match pattern"; exit 1; }
"$SEED" parse "$T/ache-negpat.ache" > "$T/ache-seed.ast"
"$T/ache-parse" "$T/ache-negpat.ache" > "$T/ache-self.ast"
diff "$T/ache-seed.ast" "$T/ache-self.ast"
check_diff "$T/ache-negpat.ache"
emit_diff "$T/ache-negpat.ache"
for dup in 'match 1 { 01 => "a", 1 => "b", _ => "c" }' \
           'match 10 { 1_0 => "a", 10 => "b", _ => "c" }' \
           'match 0 { -0 => "a", 0 => "b", _ => "c" }' \
           'match 1.5 { 1.50 => "a", 1.5 => "b", _ => "c" }' \
           'match 0 - 1 { -1 => "a", -01 => "b", _ => "c" }'; do
    printf 'fn main() { print(%s) }\n' "$dup" > "$T/ache-duppat.ache"
    expect_fail 1 "duplicate pattern accepted: $dup" "$SEED" check "$T/ache-duppat.ache" 2>/dev/null
    check_diff "$T/ache-duppat.ache"
    emit_diff "$T/ache-duppat.ache"
done
# duplicate-arm checking is a hash set, not a scan of previous arms:
# 8000 arms check in milliseconds, and a duplicate at the very end
# is still caught, seed and Ache alike
awk 'BEGIN { printf "fn main() { print(match 1 { "; for (i = 0; i < 8000; i++) printf "%d => %d, ", i, i; printf "_ => 0 }) }\n" }' > "$T/ache-bigmatch.ache"
check_diff "$T/ache-bigmatch.ache"
awk 'BEGIN { printf "fn main() { print(match 1 { "; for (i = 0; i < 8000; i++) printf "%d => %d, ", i, i; printf "42 => 0, _ => 0 }) }\n" }' > "$T/ache-bigmatchdup.ache"
check_diff "$T/ache-bigmatchdup.ache"
emit_diff "$T/ache-bigmatchdup.ache"
# trim builtin: strips space, tab, newline and carriage return
printf 'fn main() { print("[" + trim("  hi there \\t\\n") + "]") print("[" + trim("\\r\\n\\t ") + "]") print("[" + trim("x") + "]") print(len(trim("  a b  "))) }\n' > "$T/ache-trim.ache"
"$SEED" emit-c "$T/ache-trim.ache" > "$T/ache-trim.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-trim" "$T/ache-trim.c"
out=$("$T/ache-trim") || { echo "FAIL trim builtin (rc=$?)"; exit 1; }
[ "$out" = "[hi there]
[]
[x]
3" ] || { echo "FAIL trim builtin"; exit 1; }
check_diff "$T/ache-trim.ache"
emit_diff "$T/ache-trim.ache"
printf 'fn main() { print(trim(1)) }\n' > "$T/ache-trimty.ache"
expect_fail 1 "trim(int) accepted" "$SEED" check "$T/ache-trimty.ache" 2>/dev/null
check_diff "$T/ache-trimty.ache"
printf 'fn main() { print(trim("a", "b")) }\n' > "$T/ache-trimarity.ache"
expect_fail 1 "trim arity accepted" "$SEED" check "$T/ache-trimarity.ache" 2>/dev/null
check_diff "$T/ache-trimarity.ache"
# deep nesting is a clean error in every recursive construct, never a
# crash: call arguments, array literals, index, match, lambda,
# assignment chains, else-if chains and blocks all count against the
# same budget, in the seed and the Ache-written front ends alike
deep_reject() {
    rc=0; "$SEED" parse "$1" > "$T/ache-deep.out" 2> "$T/ache-deep.err" || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL deep parse rc=$rc: $1"; exit 1; }
    [ ! -s "$T/ache-deep.out" ] || { echo "FAIL deep parse wrote output: $1"; exit 1; }
    grep -q "nesting too deep" "$T/ache-deep.err" || { echo "FAIL deep parse message: $1"; exit 1; }
    rc=0; "$T/ache-parse" "$1" > "$T/ache-deep.out" 2> "$T/ache-deep.err" || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL deep ache-parse rc=$rc: $1"; exit 1; }
    [ ! -s "$T/ache-deep.out" ] || { echo "FAIL deep ache-parse wrote output: $1"; exit 1; }
    check_diff "$1"
    emit_diff "$1"
}
{ printf 'fn f(x: int) -> int { return x }\nfn main() { print('
  i=0; while [ $i -lt 300 ]; do printf 'f('; i=$((i+1)); done; printf '1'
  i=0; while [ $i -lt 300 ]; do printf ')'; i=$((i+1)); done; printf ') }\n'; } > "$T/ache-deepcall.ache"
{ printf 'fn main() { let x = '
  i=0; while [ $i -lt 300 ]; do printf '['; i=$((i+1)); done; printf '1'
  i=0; while [ $i -lt 300 ]; do printf ']'; i=$((i+1)); done; printf ' print(1) }\n'; } > "$T/ache-deeparray.ache"
{ printf 'fn main() { let mut xs = [1] print('
  i=0; while [ $i -lt 300 ]; do printf 'xs['; i=$((i+1)); done; printf '0'
  i=0; while [ $i -lt 300 ]; do printf ']'; i=$((i+1)); done; printf ') }\n'; } > "$T/ache-deepindex.ache"
{ printf 'fn main() { print('
  i=0; while [ $i -lt 300 ]; do printf 'match 1 { _ => '; i=$((i+1)); done; printf '1'
  i=0; while [ $i -lt 300 ]; do printf ' }'; i=$((i+1)); done; printf ') }\n'; } > "$T/ache-deepmatch.ache"
{ printf 'fn main() { let f = '
  i=0; while [ $i -lt 300 ]; do printf '|x| '; i=$((i+1)); done; printf 'x print(1) }\n'; } > "$T/ache-deeplambda.ache"
{ printf 'fn main() { let mut a = 0 '
  i=0; while [ $i -lt 300 ]; do printf 'a = '; i=$((i+1)); done; printf '1 print(a) }\n'; } > "$T/ache-deepassign.ache"
{ printf 'fn main() { '
  i=0; while [ $i -lt 300 ]; do printf 'if false { print(0) } else '; i=$((i+1)); done
  printf '{ print(1) } }\n'; } > "$T/ache-deepelseif.ache"
{ printf 'fn main() { '
  i=0; while [ $i -lt 300 ]; do printf 'if true { '; i=$((i+1)); done; printf 'print(1)'
  i=0; while [ $i -lt 300 ]; do printf ' }'; i=$((i+1)); done; printf ' }\n'; } > "$T/ache-deepblock.ache"
{ printf 'struct P { x: int }\nfn main() { let p = P(1) print(p'
  i=0; while [ $i -lt 600 ]; do printf '.x'; i=$((i+1)); done; printf ') }\n'; } > "$T/ache-deepfield.ache"
{ printf 'fn main() { print(1'
  i=0; while [ $i -lt 600 ]; do printf '+1'; i=$((i+1)); done; printf ') }\n'; } > "$T/ache-deepbin.ache"
{ printf 'fn main() { print(1'
  i=0; while [ $i -lt 600 ]; do printf '?'; i=$((i+1)); done; printf ') }\n'; } > "$T/ache-deeptry.ache"
for f in "$T/ache-deepcall.ache" "$T/ache-deeparray.ache" \
         "$T/ache-deepfield.ache" "$T/ache-deepbin.ache" "$T/ache-deeptry.ache" \
         "$T/ache-deepindex.ache" "$T/ache-deepmatch.ache" \
         "$T/ache-deeplambda.ache" "$T/ache-deepassign.ache" \
         "$T/ache-deepelseif.ache" "$T/ache-deepblock.ache"; do
    deep_reject "$f"
done
# a left-deep chain in a global initializer is parsed iteratively,
# so it reaches check with a very deep tree: registration must not
# infer() it before check_expr's depth guard runs (that overflowed
# the C stack at ~150k terms). Clean rejection, seed and self alike.
{ printf 'let g = 1'; awk 'BEGIN { for (i = 0; i < 200000; i++) printf "+1" }'
  printf '\nfn main() { print(g) }\n'; } > "$T/ache-deepglobal.ache"
check_diff "$T/ache-deepglobal.ache"
emit_diff "$T/ache-deepglobal.ache"
rc=0; "$SEED" check "$T/ache-deepglobal.ache" > /dev/null 2> "$T/ache-deepglobal.err" || rc=$?
[ $rc -eq 1 ] && grep -q "nesting" "$T/ache-deepglobal.err" || { echo "FAIL deepglobal rc=$rc"; exit 1; }
# many shallow calls in sequence do not accumulate nesting
{ echo 'fn f(x: int) -> int { return x }'; echo 'fn main() {'
  i=0; while [ $i -lt 300 ]; do echo '    print(f(1))'; i=$((i+1)); done; echo '}'; } > "$T/ache-shallowcalls.ache"
"$SEED" check "$T/ache-shallowcalls.ache" > /dev/null
check_diff "$T/ache-shallowcalls.ache"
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
for cmd in lex parse check emit-c info dump; do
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
printf 'fn main() { let mut counts = map_new() map_set(counts, "banana", 2) map_set(counts, "apple", 5) map_set(counts, "cherry", 1) map_set(counts, "apple", 7) print(join(map_keys(counts), ",")) for k in map_keys(counts) { print(k + "=" + str(map_get(counts, k))) } print(len(map_keys(map_new()))) }\n' > "$T/ache-mapkeys.ache"
"$SEED" emit-c "$T/ache-mapkeys.ache" > "$T/ache-mapkeys.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-mapkeys" "$T/ache-mapkeys.c"
out=$("$T/ache-mapkeys") || { echo "FAIL map_keys builtin (rc=$?)"; exit 1; }
[ "$out" = "apple,banana,cherry
apple=7
banana=2
cherry=1
0" ] || { echo "FAIL map_keys builtin"; exit 1; }
# the map hash is seeded per process, so precomputed colliding keys
# cannot force quadratic probing; observable behavior must not depend
# on the seed, and ACHE_HASH_SEED pins it for reproducibility
grep -q '/dev/urandom' "$T/ache-mapkeys.c" || { echo "FAIL map hash seed missing"; exit 1; }
out=$(ACHE_HASH_SEED=1 "$T/ache-mapkeys") || { echo "FAIL map behavior depends on hash seed (rc=$?)"; exit 1; }
out2=$(ACHE_HASH_SEED=999999 "$T/ache-mapkeys") || { echo "FAIL map behavior depends on hash seed (rc=$?)"; exit 1; }
[ "$out" = "$out2" ] || { echo "FAIL map behavior depends on hash seed"; exit 1; }
out=$("$T/ache-mapkeys") || { echo "FAIL map behavior unstable across runs (rc=$?)"; exit 1; }
out2=$("$T/ache-mapkeys") || { echo "FAIL map behavior unstable across runs (rc=$?)"; exit 1; }
[ "$out" = "$out2" ] || { echo "FAIL map behavior unstable across runs"; exit 1; }
check_diff "$T/ache-mapkeys.ache"
emit_diff "$T/ache-mapkeys.ache"
printf 'fn main() { print(map_keys(1)) }\n' > "$T/ache-mapkeysty.ache"
expect_fail 1 "map_keys(int) accepted" "$SEED" check "$T/ache-mapkeysty.ache" 2>/dev/null
check_diff "$T/ache-mapkeysty.ache"
printf 'fn main() { let mut m = map_new() print(map_keys(m, m)) }\n' > "$T/ache-mapkeysarity.ache"
expect_fail 1 "map_keys arity accepted" "$SEED" check "$T/ache-mapkeysarity.ache" 2>/dev/null
check_diff "$T/ache-mapkeysarity.ache"
# map_values builtin: the values in map_keys (sorted-key) order,
# so keys[i] and values[i] are one entry; empty map, zero and
# negative values, and a snapshot later map_set cannot reach
printf 'fn main() { let mut counts = map_new() map_set(counts, "banana", 2) map_set(counts, "apple", 5) map_set(counts, "cherry", 1) map_set(counts, "apple", 7) let ks = map_keys(counts) let vs = map_values(counts) print(len(vs)) for i in 0..len(ks) { print(ks[i] + "=" + str(vs[i])) } print(len(map_values(map_new()))) let mut m = map_new() map_set(m, "b", 0) map_set(m, "a", -3) let snap = map_values(m) print(snap[0]) print(snap[1]) map_set(m, "a", 99) map_set(m, "c", 4) print(snap[0]) print(len(snap)) print(map_values(m)[0]) print(len(map_values(m))) }\n' > "$T/ache-mapvalues.ache"
"$SEED" emit-c "$T/ache-mapvalues.ache" > "$T/ache-mapvalues.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-mapvalues" "$T/ache-mapvalues.c"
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
check_diff "$T/ache-mapvalues.ache"
emit_diff "$T/ache-mapvalues.ache"
reject "map_values type" 'fn main() { print(len(map_values(1))) }'
check_diff "$T/ache-reject.ache"
reject "map_values arity" 'fn main() { let mut m = map_new() print(len(map_values(m, m))) }'
check_diff "$T/ache-reject.ache"
reject "map_values redefinition" 'fn map_values(m: int) -> int { return m } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
reject "let shadows map_values" 'fn main() { let map_values = 1 print(map_values) }'
check_diff "$T/ache-reject.ache"
# map growth across many doublings, then updating every existing key:
# updates must not lose entries or grow the map, and the old tables
# are freed on grow (the sum pins the values, map_len pins the count)
printf 'fn main() { let mut m = map_new() for i in 0..5000 { map_set(m, "k" + str(i), i) } for i in 0..5000 { map_set(m, "k" + str(i), i * 2) } let mut sum = 0 for i in 0..5000 { sum = sum + map_get(m, "k" + str(i)) } print(sum) print(map_len(m)) }\n' > "$T/ache-mapgrow.ache"
"$SEED" emit-c "$T/ache-mapgrow.ache" > "$T/ache-mapgrow.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-mapgrow" "$T/ache-mapgrow.c"
out=$("$T/ache-mapgrow") || { echo "FAIL map grow/update (rc=$?)"; exit 1; }
[ "$out" = "24995000
5000" ] || { echo "FAIL map grow/update"; exit 1; }
emit_diff "$T/ache-mapgrow.ache"
# long keys: the same key object, an equal-but-distinct key, an
# update through the distinct key, and growth over 2000 long keys
# looked up through freshly built (distinct) key strings
printf 'fn main() { let mut m = map_new() let k = repeat("k", 1000) map_set(m, k, 7) print(map_get(m, k)) print(map_get(m, repeat("k", 1000))) map_set(m, repeat("k", 1000), 9) print(map_get(m, k)) print(map_len(m)) print(map_has(m, k)) print(map_has(m, repeat("k", 999))) let pad = repeat("x", 200) for i in 0..2000 { map_set(m, pad + str(i), i) } let mut sum = 0 for i in 0..2000 { sum = sum + map_get(m, pad + str(i)) } print(sum) print(map_len(m)) print(len(map_keys(m))) }\n' > "$T/ache-maplongkey.ache"
"$SEED" emit-c "$T/ache-maplongkey.ache" > "$T/ache-maplongkey.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-maplongkey" "$T/ache-maplongkey.c"
[ "$("$T/ache-maplongkey")" = "7
7
9
1
1
0
1999000
2001
2001" ] || { echo "FAIL map long keys"; exit 1; }
check_diff "$T/ache-maplongkey.ache"
emit_diff "$T/ache-maplongkey.ache"
printf 'fn main() { let mut m = map_new() map_set(m, "alpha", 1) map_set(m, "beta", 2) let mut c = copy(m) print(map_get(c, "alp" + "ha")) print(map_has(c, "be" + "ta")) map_set(c, "alp" + "ha", 10) print(map_get(c, "alpha")) print(map_get(m, "alpha")) for i in 0..2000 { map_set(c, "k" + str(i), i) } let mut sum = 0 for i in 0..2000 { sum = sum + map_get(c, "k" + str(i)) } print(sum) print(map_len(c)) print(len(map_keys(c))) print(map_len(m)) }\n' > "$T/ache-mapcopy.ache"
"$SEED" emit-c "$T/ache-mapcopy.ache" > "$T/ache-mapcopy.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-mapcopy" "$T/ache-mapcopy.c"
[ "$("$T/ache-mapcopy")" = "1
1
10
1
1999000
2002
2002
2" ] || { echo "FAIL map copy hashes"; "$T/ache-mapcopy"; exit 1; }
check_diff "$T/ache-mapcopy.ache"
emit_diff "$T/ache-mapcopy.ache"
# map_remove deletes a key and reports whether it was present;
# the table has no tombstones, so deletion backward-shifts the
# probe cluster -- removing half of 5000 keys (and keys from a
# small, dense table) must leave every survivor findable
printf 'fn main() { let mut m = map_new() map_set(m, "a", 1) map_set(m, "b", 2) print(map_remove(m, "a")) print(map_has(m, "a")) print(map_get(m, "b")) print(map_len(m)) print(map_remove(m, "a")) print(map_remove(m, "zz")) map_set(m, "a", 9) print(map_get(m, "a")) print(map_len(m)) let mut big = map_new() for i in 0..5000 { map_set(big, "k" + str(i), i) } for i in 0..5000 { if i %% 2 == 0 { map_remove(big, "k" + str(i)) } } print(map_len(big)) let mut sum = 0 let mut missing = 0 for i in 0..5000 { if i %% 2 == 0 { if map_has(big, "k" + str(i)) { missing += 1 } } else { sum = sum + map_get(big, "k" + str(i)) } } print(sum) print(missing) for i in 0..5000 { map_remove(big, "k" + str(i)) } print(map_len(big)) print(map_remove(big, "k1")) map_set(big, "k1", 42) print(map_get(big, "k1")) let mut small = map_new() for i in 0..11 { map_set(small, "s" + str(i), i) } for i in 0..11 { map_remove(small, "s" + str(i)) let mut left = 0 for j in i + 1..11 { left = left + map_get(small, "s" + str(j)) } print(left) } print(map_len(small)) }' > "$T/ache-mapremove.ache"
"$SEED" emit-c "$T/ache-mapremove.ache" > "$T/ache-mapremove.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-mapremove" "$T/ache-mapremove.c"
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
check_diff "$T/ache-mapremove.ache"
emit_diff "$T/ache-mapremove.ache"
reject "map_remove immutable" 'fn main() { let m = map_new() print(map_remove(m, "k")) }'
check_diff "$T/ache-reject.ache"
reject "map_remove key type" 'fn main() { let mut m = map_new() print(map_remove(m, 1)) }'
check_diff "$T/ache-reject.ache"
reject "map_remove arity" 'fn main() { let mut m = map_new() print(map_remove(m)) }'
check_diff "$T/ache-reject.ache"
reject "map_remove redefinition" 'fn map_remove(m: int, k: string) -> bool { return true } fn main() { }'
check_diff "$T/ache-reject.ache"
# match arms may return arrays and maps, not only scalars
printf 'fn main() { let x = 2 let ys = match x { 1 => [10, 20], _ => [30, 40, 50] } print(len(ys)) print(ys[2]) let ss = match x { 2 => ["a", "b"], _ => ["c"] } print(join(ss, "-")) let mut m = match x { 2 => map_new(), _ => map_new() } map_set(m, "k", 9) print(map_get(m, "k")) }\n' > "$T/ache-matcharr.ache"
"$SEED" emit-c "$T/ache-matcharr.ache" > "$T/ache-matcharr.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-matcharr" "$T/ache-matcharr.c"
out=$("$T/ache-matcharr") || { echo "FAIL match array/map result (rc=$?)"; exit 1; }
[ "$out" = "3
50
a-b
9" ] || { echo "FAIL match array/map result"; exit 1; }
check_diff "$T/ache-matcharr.ache"
emit_diff "$T/ache-matcharr.ache"
# join copies at an offset, never rescans the accumulated string
printf 'fn main() { let mut parts = split("", ",") for i in 0..1000 { push(parts, "ab") } let s = join(parts, "-") print(len(s)) print(slice(s, 0, 8)) print(slice(s, len(s) - 5, len(s))) print(join(split("", ","), "-") == "") }\n' > "$T/ache-join.ache"
"$SEED" emit-c "$T/ache-join.ache" > "$T/ache-join.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-join" "$T/ache-join.c"
out=$("$T/ache-join") || { echo "FAIL join builtin (rc=$?)"; exit 1; }
[ "$out" = "2999
ab-ab-ab
ab-ab
1" ] || { echo "FAIL join builtin"; exit 1; }
check_diff "$T/ache-join.ache"
emit_diff "$T/ache-join.ache"
# arguments, array elements and index operands evaluate left to
# right, never in the C compiler's order: a read before a side
# effect sees the old value, nested calls keep their order, and
# map_set stores the value under the key evaluated before it
printf 'struct P { x: int, y: int }\nlet mut n = 0\nlet mut x = 10\nlet mut xs = [10, 20]\nfn next() -> int { n = n + 1 return n }\nfn pair(a: int, b: int) -> int { return a * 10 + b }\nfn bump() -> int { x = 99 return 1 }\nfn reseat() -> int { xs = [99, 99] return 0 }\nfn key() -> string { n = n + 1 return "k" + str(n) }\nfn main() { print(pair(next(), next())) let ys = [next(), next(), next()] print(ys[0] * 100 + ys[1] * 10 + ys[2]) print(pair(x, bump())) print(x) let p = P(next(), next()) print(p.x * 10 + p.y) print(pair(pair(next(), next()), next())) print(xs[reseat()]) let mut m = map_new() map_set(m, key(), next()) print(join(map_keys(m), ",")) print(map_get(m, "k11")) print(slice("abcdef", next() - 13, next() - 10)) }\n' > "$T/ache-argorder.ache"
"$SEED" emit-c "$T/ache-argorder.ache" > "$T/ache-argorder.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-argorder" "$T/ache-argorder.c"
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
check_diff "$T/ache-argorder.ache"
emit_diff "$T/ache-argorder.ache"
# binary operands evaluate left to right too; && and || still
# short-circuit, so the right side of a decided || never runs
printf 'let mut n = 0\nlet mut x = 10\nfn next() -> int { n = n + 1 return n }\nfn bump() -> int { x = 99 return 1 }\nfn word() -> string { n = n + 1 return str(n) }\nfn main() { print(x + bump()) print(next() * 10 + next()) print(word() + word()) print(next() < next()) print(x == bump()) print(next() / next()) print(true || bump() == 1) print(x) }\n' > "$T/ache-binorder.ache"
"$SEED" emit-c "$T/ache-binorder.ache" > "$T/ache-binorder.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-binorder" "$T/ache-binorder.c"
out=$("$T/ache-binorder") || { echo "FAIL binary operand evaluation order (rc=$?)"; exit 1; }
[ "$out" = "11
12
34
1
0
0
1
99" ] || { echo "FAIL binary operand evaluation order"; exit 1; }
check_diff "$T/ache-binorder.ache"
emit_diff "$T/ache-binorder.ache"
# a string + chain joins in one ache_concat allocation; the
# leaves still evaluate left to right, compound assignment and
# parenthesised sub-chains included
printf 'let mut n = 0\nfn word() -> string { n = n + 1 return str(n) }\nfn main() { print(word() + "-" + word() + "-" + word()) let a = repeat("a", 100) let b = repeat("b", 100) print(len(a + b + a + b + a + b + a + b)) print(a + "x" + b == a + "x" + b) print("lit" + "eral" + str(42) + "!") let mut s = "start" s += "-" + word() + "-" + word() print(s) print(("p" + word()) + ("q" + word() + "r")) let ws = ["x", "y"] print(ws[0] + ws[1] + ws[0]) print("" + "a" + "" + "b" + "") print(len("1" + "2" + "3" + "4" + "5" + "6" + "7" + "8" + "9" + "0" + "1" + "2" + "3" + "4" + "5" + "6" + "7" + "8" + "9" + "0")) }\n' > "$T/ache-concatchain.ache"
"$SEED" emit-c "$T/ache-concatchain.ache" > "$T/ache-concatchain.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-concatchain" "$T/ache-concatchain.c"
[ "$("$T/ache-concatchain")" = "1-2-3
800
1
literal42!
start-4-5
p6q7r
xyx
ab
20" ] || { echo "FAIL concat chain"; "$T/ache-concatchain"; exit 1; }
check_diff "$T/ache-concatchain.ache"
emit_diff "$T/ache-concatchain.ache"
printf 'let mut n = 0\nfn word() -> string { n = n + 1 return str(n) }\nfn main() { let a = "a" print(a+a+a+a+a+a+a+a+a+a+a+a+a+a+a+a+a+a) print("-" + word() + "-" + word()) let mut ws = ["x", "y"] ws[0] += word() + "-" + word() print(ws[0]) }\n' > "$T/ache-concatmany.ache"
"$SEED" emit-c "$T/ache-concatmany.ache" > "$T/ache-concatmany.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-concatmany" "$T/ache-concatmany.c"
[ "$("$T/ache-concatmany")" = "aaaaaaaaaaaaaaaaaa
-1-2
x3-4" ] || { echo "FAIL concat many parts"; "$T/ache-concatmany"; exit 1; }
check_diff "$T/ache-concatmany.ache"
emit_diff "$T/ache-concatmany.ache"
# a literal xor must compile under -Werror: bare 2LL ^ 1LL in the
# generated C trips gcc -Wxor-used-as-pow
printf 'let g = 2 ^ 1\nlet mut n = 0\nfn next() -> int { n = n + 1 return n }\nfn main() { print(2 ^ 1) print(5 ^ 3) print(g) print(-5 ^ 3) print(next() ^ next()) }\n' > "$T/ache-xorlit.ache"
"$SEED" emit-c "$T/ache-xorlit.ache" > "$T/ache-xorlit.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-xorlit" "$T/ache-xorlit.c"
out=$("$T/ache-xorlit") || { echo "FAIL literal xor (rc=$?)"; exit 1; }
[ "$out" = "3
6
3
-8
3" ] || { echo "FAIL literal xor"; exit 1; }
check_diff "$T/ache-xorlit.ache"
emit_diff "$T/ache-xorlit.ache"
# legal Ache that looks like a C bug must still compile under
# -Werror: self-comparisons, a self-assignment and a baseless
# recursive function (dead until called) trip
# -Wtautological-compare, -Wself-assign (clang) and
# -Winfinite-recursion in the generated C
printf 'fn f(n: int) -> int { return f(n + 1) }\nfn main() { let mut x = 5 let b = true x = x print(x == x) print(x < x) print(b == b) print(x) print(1) }\n' > "$T/ache-selfcmp.ache"
"$SEED" emit-c "$T/ache-selfcmp.ache" > "$T/ache-selfcmp.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-selfcmp" "$T/ache-selfcmp.c"
out=$("$T/ache-selfcmp") || { echo "FAIL self-comparison (rc=$?)"; exit 1; }
[ "$out" = "1
0
1
5
1" ] || { echo "FAIL self-comparison"; exit 1; }
check_diff "$T/ache-selfcmp.ache"
emit_diff "$T/ache-selfcmp.ache"
# an equality condition is emitted parenthesised like every other
# operator -- if ((x == 1)) -- which clang reads as a mistyped
# assignment and rejects under -Werror (-Wparentheses-equality);
# gcc does not warn, so this needs clang when it is available.
# examples/arrays.ache (if x == 1) is the same shape
printf 'fn main() { let mut i = 0 while i == 0 { i = 1 } if i == 1 { print(i) } let f = 1.5 if f == 1.5 { print(f) } let b = true if b == true { print(b) } }
' > "$T/ache-eqcond.ache"
"$SEED" emit-c "$T/ache-eqcond.ache" > "$T/ache-eqcond.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-eqcond" "$T/ache-eqcond.c"
out=$("$T/ache-eqcond") || { echo "FAIL equality condition (rc=$?)"; exit 1; }
[ "$out" = "1
1.5
1" ] || { echo "FAIL equality condition"; exit 1; }
if command -v clang > /dev/null 2>&1; then
    # the documented seed build is cc -O2 -Wall -Wextra -Werror;
    # where cc is clang that must work too: a label followed by a
    # declaration (a C23 extension) and a set-but-unused global
    # both failed it while gcc stayed silent
    clang -O2 -Wall -Wextra -Werror -o "$T/ache-seed-clang" seed/ache.c seed/native_build.c
    "$T/ache-seed-clang" check examples/hello.ache > /dev/null
    clang -O2 -Wall -Wextra -Werror -o "$T/ache-eqcond-clang" "$T/ache-eqcond.c"
    out=$("$T/ache-eqcond-clang") || { echo "FAIL equality condition (clang) (rc=$?)"; exit 1; }
    [ "$out" = "1
1.5
1" ] || { echo "FAIL equality condition (clang)"; exit 1; }
    "$SEED" emit-c examples/arrays.ache > "$T/ache-arrays-clang.c"
    clang -O2 -Wall -Wextra -Werror -o "$T/ache-arrays-clang" "$T/ache-arrays-clang.c"
    "$T/ache-arrays-clang" | diff - tests/arrays.expected
fi
# generated C is POSIX C, not GNU C: under a strict -std=c11 the
# headers hide stack_t/sigaltstack/nanosleep and friends unless
# the prelude asks for POSIX 2008 with XSI first
# (_XOPEN_SOURCE 700; sigaltstack/SA_ONSTACK are XSI)
cc -std=c11 -O2 -Wall -Wextra -Werror -o "$T/ache-eqcond-c11" "$T/ache-eqcond.c"
[ "$("$T/ache-eqcond-c11")" = "1
1.5
1" ] || { echo "FAIL equality condition (strict C11)"; exit 1; }
check_diff "$T/ache-eqcond.ache"
emit_diff "$T/ache-eqcond.ache"
# a constant out-of-bounds byte_at/slice is a runtime trap, not
# a compile error: inlined into main, the C compiler can prove
# the access out of bounds and -Werror array-bounds would
# reject generated C for a program check accepted
printf 'fn main() { print(byte_at("ab", 5)) }\n' > "$T/ache-oob1.ache"
"$SEED" emit-c "$T/ache-oob1.ache" > "$T/ache-oob1.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-oob1" "$T/ache-oob1.c"
rc=0; err=$($TO "$T/ache-oob1" 2>&1 >/dev/null) || rc=$?
[ $rc -eq 1 ] && [ "$err" = "byte index out of bounds" ] || { echo "FAIL const byte_at oob rc=$rc err=$err"; exit 1; }
emit_diff "$T/ache-oob1.ache"
printf 'fn main() { print(slice("ab", 0, 5)) }\n' > "$T/ache-oob2.ache"
"$SEED" emit-c "$T/ache-oob2.ache" > "$T/ache-oob2.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-oob2" "$T/ache-oob2.c"
rc=0; err=$($TO "$T/ache-oob2" 2>&1 >/dev/null) || rc=$?
[ $rc -eq 1 ] && [ "$err" = "slice out of bounds" ] || { echo "FAIL const slice oob rc=$rc err=$err"; exit 1; }
emit_diff "$T/ache-oob2.ache"
# str_float is the shortest string that parses back to the same
# float; parse_float is strict (no hex, no underscores, no partial
# parses) and reports bad input as NaN, detectable with x != x
printf 'fn main() { print(str_float(0.1)) print(str_float(1.5)) print(str_float(100.0)) print(str_float(0.0001)) print(str_float(0.00001)) print(str_float(123456789.25)) print(parse_float("2.5") + parse_float(" .5e2 ")) print(str_float(parse_float("1e16"))) print(str_float(parse_float("-0.0"))) print(str_float(parse_float("inf"))) print(str_float(parse_float("-inf"))) print(str_float(parse_float("nan"))) let a = parse_float("1_0") print(a != a) let b = parse_float("0x10") print(b != b) let c = parse_float("1e") print(c != c) let d = parse_float("") print(d != d) print(str_float(parse_float("1e999"))) print(parse_float(str_float(0.1)) == 0.1) }\n' > "$T/ache-floats.ache"
"$SEED" emit-c "$T/ache-floats.ache" > "$T/ache-floats.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-floats" "$T/ache-floats.c"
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
printf 'fn main() { print(0.123456789) print(str_float(0.123456789)) print(100.0) print(0.0) print(parse_float("-0.0")) print(123456789.25) print(1.0 / 0.0) print(0.0 / 0.0) eprint(0.123456789) }\n' > "$T/ache-printfloat.ache"
"$SEED" emit-c "$T/ache-printfloat.ache" > "$T/ache-printfloat.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-printfloat" "$T/ache-printfloat.c"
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
printf 'fn main() { print(str_float(7.120236347223045e-307)) print(str_float(-7.120236347223045e-307)) print(str_float(5.858190679279809e-244)) print(parse_float(str_float(7.120236347223045e-307)) == 7.120236347223045e-307) }\n' > "$T/ache-floatpow2.ache"
"$SEED" emit-c "$T/ache-floatpow2.ache" > "$T/ache-floatpow2.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-floatpow2" "$T/ache-floatpow2.c"
out=$("$T/ache-floatpow2") || { echo "FAIL str_float power of two (rc=$?)"; exit 1; }
[ "$out" = "7.120236347223045e-307
-7.120236347223045e-307
5.858190679279809e-244
1" ] || { echo "FAIL str_float power of two"; "$T/ache-floatpow2"; exit 1; }
emit_diff "$T/ache-floatpow2.ache"
# generated C must stay -Werror clean under a sanitizer build too:
# at -O1 with UBSan, gcc inlines ache_str_float into main and loses
# the p <= 17 loop bound, so the neighbour-candidate snprintf used
# to fail -Werror=format-truncation (the %0* width looked unbounded)
printf 'int main(void) { return 0; }\n' > "$T/ache-ubsan-probe.c"
if cc -O1 -fsanitize=undefined -o "$T/ache-ubsan-probe" "$T/ache-ubsan-probe.c" 2>/dev/null; then
    cc -O1 -g -fsanitize=undefined -fno-sanitize-recover=all -Wall -Wextra -Werror -o "$T/ache-floats-ubsan" "$T/ache-floats.c"
    [ "$("$T/ache-floats-ubsan")" = "$("$T/ache-floats")" ] || { echo "FAIL str_float ubsan output"; exit 1; }
    "$SEED" emit-c compiler/emit.ache > "$T/ache-selfemit-ubsan.c"
    cc -O1 -g -fsanitize=undefined -fno-sanitize-recover=all -Wall -Wextra -Werror -o "$T/ache-selfemit-ubsan" "$T/ache-selfemit-ubsan.c"
fi
# the str_float search probes precisions from the 17-digit
# spelling instead of formatting each one; the spellings must
# stay byte-identical, subnormals and carry cases included, and
# every spelling in a sweep must parse back to its value
printf 'fn main() { let mut bad = 0 let mut total = 0 for i in 1..20000 { let x = i * 0.37 + 0.1 total += len(str_float(x)) if parse_float(str_float(x)) != x { bad += 1 } } for i in 1..5000 { let x = i * 1.5 total += len(str_float(x)) if parse_float(str_float(x)) != x { bad += 1 } } print(total) print(bad) print(str_float(parse_float("3.92112690147335e-310"))) print(str_float(parse_float("5e-324"))) print(str_float(1.7976931348623157e308)) print(str_float(9.999999999999999e15)) print(str_float(9999999999999998.0)) print(str_float(0.30000000000000004)) print(str_float(2.2250738585072014e-308)) print(str_float(123456789012345680.0)) }\n' > "$T/ache-strfloatfast.ache"
"$SEED" emit-c "$T/ache-strfloatfast.ache" > "$T/ache-strfloatfast.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-strfloatfast" "$T/ache-strfloatfast.c"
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
printf 'fn main() { print("out1") eprint("err1") print("out2") eprint(42) }\n' > "$T/ache-eprintorder.ache"
"$SEED" emit-c "$T/ache-eprintorder.ache" > "$T/ache-eprintorder.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-eprintorder" "$T/ache-eprintorder.c"
"$T/ache-eprintorder" > "$T/ache-eprintorder.out" 2>&1
out=$(cat "$T/ache-eprintorder.out") || { echo "FAIL print/eprint order (rc=$?)"; exit 1; }
[ "$out" = "out1
err1
out2
42" ] || { echo "FAIL print/eprint order"; cat "$T/ache-eprintorder.out"; exit 1; }
emit_diff "$T/ache-eprintorder.ache"
# str/print/eprint of ints format by hand, not snprintf/printf;
# the spellings, including INT64_MIN, and the stream order stay
printf 'fn main() { print(str(0)) print(str(-1)) print(str(9223372036854775807)) print(str(-9223372036854775807 - 1)) print(0) print(-42) print(9223372036854775807) print(-9223372036854775807 - 1) print("out") eprint(-7) eprint(9223372036854775807) print(true) eprint(false) }\n' > "$T/ache-intfmt.ache"
"$SEED" emit-c "$T/ache-intfmt.ache" > "$T/ache-intfmt.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-intfmt" "$T/ache-intfmt.c"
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
# parse_int is strict like parse_float: surrounding whitespace and a
# sign are fine, anything else traps instead of silently returning a
# partial or saturated value; parse_float accepts +inf like -inf
printf 'fn main() { print(parse_int("42")) print(parse_int(" -7 ")) print(parse_int("+8")) print(parse_int("9223372036854775807")) print(parse_int("-9223372036854775808")) print(parse_int("00012")) print(str_float(parse_float("+inf"))) }\n' > "$T/ache-parseint.ache"
"$SEED" emit-c "$T/ache-parseint.ache" > "$T/ache-parseint.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-parseint" "$T/ache-parseint.c"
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
    "$SEED" emit-c "$T/ache-parseint.ache" > "$T/ache-parseint.c"
    cc -O2 -Wall -Wextra -Werror -o "$T/ache-parseint" "$T/ache-parseint.c"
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
printf 'fn main() { print(parse_int_or("42", -1)) print(parse_int_or(" -7 ", -1)) print(parse_int_or("+8", -1)) print(parse_int_or("9223372036854775807", -1)) print(parse_int_or("-9223372036854775808", -1)) print(parse_int_or("", -1)) print(parse_int_or("abc", -1)) print(parse_int_or("42abc", -1)) print(parse_int_or("0x10", -1)) print(parse_int_or("9223372036854775808", -1)) print(parse_int_or("-9223372036854775809", -1)) print(parse_int_or("-", 7)) print(parse_float_or("1.5", 9.5)) print(parse_float_or(" -2.25e2 ", 9.5)) print(parse_float_or(".5", 9.5)) print(parse_float_or("", 9.5)) print(parse_float_or("abc", 9.5)) print(parse_float_or("1.5x", 9.5)) print(parse_float_or("1e", 9.5)) print(parse_float_or(".", 9.5)) print(str_float(parse_float_or("inf", 9.5))) print(str_float(parse_float_or("-inf", 9.5))) print(is_nan(parse_float_or("nan", 9.5))) print(str_float(parse_float_or("1e999", 9.5))) print(str_float(parse_float_or("-1e-999", 9.5))) }\n' > "$T/ache-parseor.ache"
"$SEED" emit-c "$T/ache-parseor.ache" > "$T/ache-parseor.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-parseor" "$T/ache-parseor.c"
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
reject "let shadows parse_int_or" 'fn main() { let parse_int_or = 1 print(parse_int_or) }'
check_diff "$T/ache-reject.ache"
# a trapping literal operand still sequences: the left trap fires
# before the right side runs, and a struct assignment expression
# keeps its type name when it becomes a sequenced argument
printf 'fn t(n: int) -> int { print(n) return n }\nfn add2(a: int, b: int) -> int { return a + b }\nfn main() { print(add2(1 / 0, t(2))) }\n' > "$T/ache-traporder.ache"
"$SEED" emit-c "$T/ache-traporder.ache" > "$T/ache-traporder.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-traporder" "$T/ache-traporder.c"
expect_fail 1 "trap order ran" "$T/ache-traporder" > "$T/ache-traporder.out" 2> "$T/ache-traporder.err"
[ ! -s "$T/ache-traporder.out" ] || { echo "FAIL right side ran before left trap"; exit 1; }
grep -q "division by zero" "$T/ache-traporder.err" || { echo "FAIL trap order message"; exit 1; }
emit_diff "$T/ache-traporder.ache"
# constant folding: pure constant subtrees fold to one literal,
# literal string concatenation becomes adjacent C literals, and a
# provably safe constant divisor/shift drops the runtime trap
# check -- but a divisor of -1 keeps ache_div (INT64_MIN / -1
# traps), and trapping constants stay runtime traps
printf '%s\n' 'fn main() { print(1 + 2 * 3) print(100 / 7) print(1 << 10) print("hello" + " " + "world") print(len("hello")) print(byte_at("hello", 1)) print(9223372036854775807 + 1) let mut x = 41 print(x / 2) print(x % 2) print(x << 3) x /= 4 print(x) print(x / -1) let a = [1, 2, 3] print(len(a)) print(2 < 3) print("abc" == "abc") }' > "$T/ache-fold.ache"
"$SEED" emit-c "$T/ache-fold.ache" > "$T/ache-fold.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-fold" "$T/ache-fold.c"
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
grep -qF 'puts("hello" " " "world")' "$T/ache-fold.c" || { echo "FAIL literal concat not adjacent literals"; exit 1; }
grep -qF '(ache_v_x / 2LL)' "$T/ache-fold.c" || { echo "FAIL safe divisor kept ache_div"; exit 1; }
grep -qF 'ache_div(ache_v_x, -1LL)' "$T/ache-fold.c" || { echo "FAIL divisor -1 lost its trap check"; exit 1; }
grep -qF 'INT64_MIN' "$T/ache-fold.c" || { echo "FAIL folded INT64_MIN spelling"; exit 1; }
emit_diff "$T/ache-fold.ache"
printf 'fn main() { print(1 << 64) }\n' > "$T/ache-foldtrap.ache"
"$SEED" emit-c "$T/ache-foldtrap.ache" > "$T/ache-foldtrap.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-foldtrap" "$T/ache-foldtrap.c"
expect_fail 1 "constant shift trap folded away" "$T/ache-foldtrap" > "$T/ache-foldtrap.out" 2> "$T/ache-foldtrap.err"
grep -q "shift count out of range" "$T/ache-foldtrap.err" || { echo "FAIL constant shift trap message"; exit 1; }
emit_diff "$T/ache-foldtrap.ache"
printf 'struct Point { x: int, y: int }\nlet mut n = 0\nfn next() -> int { n = n + 1 return n }\nfn take(p: Point, k: int) -> int { return p.x * 10 + p.y + k }\nfn main() { let mut q = Point(0, 0) let p = Point(3, 4) print(take(q = p, next())) print(take(match next() { 2 => q = Point(5, 6), _ => Point(9, 9) }, next())) }\n' > "$T/ache-assignarg.ache"
"$SEED" emit-c "$T/ache-assignarg.ache" > "$T/ache-assignarg.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-assignarg" "$T/ache-assignarg.c"
out=$("$T/ache-assignarg") || { echo "FAIL struct assignment argument (rc=$?)"; exit 1; }
[ "$out" = "35
59" ] || { echo "FAIL struct assignment argument"; exit 1; }
check_diff "$T/ache-assignarg.ache"
emit_diff "$T/ache-assignarg.ache"
# fields builtin: split on any run of whitespace, no empty pieces
printf '%s\n' 'fn main() { print(join(fields("  alpha  beta\tgamma\n delta  "), ",")) print(len(fields(""))) print(len(fields("   \t\n "))) print(join(fields("solo"), ",")) let mut ws = fields("a b") push(ws, "c") print(join(ws, "-")) }' > "$T/ache-fields.ache"
"$SEED" emit-c "$T/ache-fields.ache" > "$T/ache-fields.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-fields" "$T/ache-fields.c"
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
printf '%s\n' 'fn main() { print(join(split("a,,b,", ","), "|")) print(len(split("a,,b,", ","))) print(join(split("aaa", "aa"), "|")) print(join(split("xxxx", "xx"), "|")) print(join(split("abc", ""), "|")) print(len(split("", "x"))) print(join(split("aXXbXXc", "XX"), "|")) let mut ps = split("one,two,three", ",") ps[1] = "TWO" push(ps, "four") print(join(ps, "-")) print(len(ps[0]) + len(ps[2])) let big = split(repeat("ab,cd,", 5000), ",") print(len(big)) print(big[9999]) print(big[10000] == "") print(join(fields("  a\rb\tc  d "), "|")) }' > "$T/ache-splitparts.ache"
"$SEED" emit-c "$T/ache-splitparts.ache" > "$T/ache-splitparts.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-splitparts" "$T/ache-splitparts.c"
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
printf 'fn main() { let mut ws = split_once("k=v=w", "=") print(len(ws)) print(join(ws, "|")) ws = rsplit_once("k=v=w", "=") print(len(ws)) print(join(ws, "|")) ws = split_once("nope", "=") print(len(ws)) print(join(ws, "|")) ws = rsplit_once("nope", "=") print(len(ws)) print(join(ws, "|")) ws = split_once("=v", "=") print(len(ws)) print(join(ws, "|")) ws = split_once("k=", "=") print(len(ws)) print(join(ws, "|")) ws = split_once("", "=") print(len(ws)) print(join(ws, "|")) ws = split_once("abc", "") print(len(ws)) print(join(ws, "|")) ws = rsplit_once("abc", "") print(len(ws)) print(join(ws, "|")) ws = split_once("", "") print(len(ws)) print(join(ws, "|")) ws = rsplit_once("", "") print(len(ws)) print(join(ws, "|")) ws = split_once("a::b::c", "::") print(len(ws)) print(join(ws, "|")) ws = rsplit_once("a::b::c", "::") print(len(ws)) print(join(ws, "|")) ws = split_once("aaa", "aa") print(len(ws)) print(join(ws, "|")) ws = rsplit_once("aaa", "aa") print(len(ws)) print(join(ws, "|")) let kv = split_once("port=8080", "=") print(kv[0]) print(parse_int(kv[1])) }\n' > "$T/ache-splitonce.ache"
"$SEED" emit-c "$T/ache-splitonce.ache" > "$T/ache-splitonce.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-splitonce" "$T/ache-splitonce.c"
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
reject "let shadows split_once" 'fn main() { let split_once = 1 print(split_once) }'
check_diff "$T/ache-reject.ache"
# every builtin name stays reserved (the seed dispatches on name
# length; a name dropped from its length group would silently
# become definable), and near-miss names stay definable
for bn in clamp signum pow_int capitalize is_alnum map_remove print len push pop remove_at insert clear truncate swap read_file write_file arg arg_count byte_at slice eprint exit map_new map_get map_get_or map_has map_set map_len join split chr str parse_int starts_with contains index_of last_index_of index_of_from count is_digit is_alpha is_space is_upper is_lower is_hex_digit is_nan is_inf is_finite floor ceil sqrt ends_with replace repeat trim trim_chars pad_left pad_right upper lower map_keys parse_float str_float fields to_int to_float parse_int_or parse_float_or trim_start trim_end round trunc lines strip_prefix strip_suffix split_once rsplit_once env_get env_has append_file sort read_line read_stdin write_bytes make_executable now_ms monotonic_ms sleep_ms abs min max gcd lcm sort_strings reverse list_dir path_join path_dir path_base path_ext path_stem to_bytes from_bytes file_exists is_dir is_file file_size file_readable mkdir mkdir_all remove_file rename_file copy_file copy map_values read_bytes remove_dir; do
    printf 'fn %s() -> int { return 1 }\nfn main() { print(1) }\n' "$bn" > "$T/ache-reserved.ache"
    expect_fail 1 "builtin $bn redefined" "$SEED" check "$T/ache-reserved.ache" 2>/dev/null
done
printf '%s\n' 'fn printx() -> int { return 1 } fn prin() -> int { return 2 } fn map_getx() -> int { return 3 } fn main() { print(printx() + prin() + map_getx()) }' > "$T/ache-nearmiss.ache"
"$SEED" emit-c "$T/ache-nearmiss.ache" > "$T/ache-nearmiss.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-nearmiss" "$T/ache-nearmiss.c"
[ "$("$T/ache-nearmiss")" = "6" ] || { echo "FAIL near-miss builtin names"; exit 1; }
check_diff "$T/ache-nearmiss.ache"
emit_diff "$T/ache-nearmiss.ache"
# for over an array snapshots the elements at entry: pushing inside
# the body does not extend the iteration (and cannot make it endless),
# and no other mutation in the body changes what the loop sees either.
# The mutations still happen to the array itself, as the lengths and
# final contents below show
printf 'fn main() { let mut xs = [1, 2, 3] let mut n = 0 for x in xs { n += 1 push(xs, 9) } print(n) print(len(xs)) let mut ws = ["a", "b"] let mut m = 0 for w in ws { m += 1 push(ws, "z") } print(m) print(len(ws)) for x in xs { print(x) } }\n' > "$T/ache-forsnap.ache"
"$SEED" emit-c "$T/ache-forsnap.ache" > "$T/ache-forsnap.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-forsnap" "$T/ache-forsnap.c"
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
printf 'fn main() { let mut xs = [10, 20, 30, 40, 50] for x in xs { print(x) remove_at(xs, 0) } print(len(xs)) }\n' > "$T/ache-forsnap-rm.ache"
"$SEED" emit-c "$T/ache-forsnap-rm.ache" > "$T/ache-forsnap-rm.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-forsnap-rm" "$T/ache-forsnap-rm.c"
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
printf 'fn main() { let mut xs = [10, 20, 30] for x in xs { print(x) insert(xs, 0, 99) } print(len(xs)) print(xs[0]) }\n' > "$T/ache-forsnap-insert.ache"
"$SEED" emit-c "$T/ache-forsnap-insert.ache" > "$T/ache-forsnap-insert.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-forsnap-insert" "$T/ache-forsnap-insert.c"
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
printf 'fn main() { let mut xs = [7, 8, 9] let mut n = 0 for x in xs { print(x) if n == 0 { clear(xs) push(xs, 70) push(xs, 80) push(xs, 90) } n += 1 } print(len(xs)) print(xs[0]) }\n' > "$T/ache-forsnap-clear.ache"
"$SEED" emit-c "$T/ache-forsnap-clear.ache" > "$T/ache-forsnap-clear.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-forsnap-clear" "$T/ache-forsnap-clear.c"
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
printf 'fn main() { let mut xs = [10, 20, 30, 40, 50] let mut n = 0 let mut popped = 0 for x in xs { print(x) if n == 0 { swap(xs, 0, 4) } if n == 1 { xs[0] = 99 } if n == 2 { popped = pop(xs) } if n == 3 { truncate(xs, 1) } if n == 4 { push(xs, 77) } n += 1 } print(len(xs)) print(xs[0]) print(xs[1]) print(popped) }\n' > "$T/ache-forsnap-mutate.ache"
"$SEED" emit-c "$T/ache-forsnap-mutate.ache" > "$T/ache-forsnap-mutate.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-forsnap-mutate" "$T/ache-forsnap-mutate.c"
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
printf 'fn main() { let mut xs = [10, 20, 30] let mut n = 0 for x in xs { print(x) for y in xs { print(y + 100) if n == 0 { remove_at(xs, 0) } n += 1 } } print(len(xs)) }\n' > "$T/ache-forsnap-nested.ache"
"$SEED" emit-c "$T/ache-forsnap-nested.ache" > "$T/ache-forsnap-nested.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-forsnap-nested" "$T/ache-forsnap-nested.c"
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
printf 'fn search() -> int { let mut xs = [10, 20, 30] for x in xs { for y in xs { if y == 20 { return x + y } } } return 0 - 1 } fn main() { print(search()) print(search()) }\n' > "$T/ache-forsnap-ret.ache"
"$SEED" emit-c "$T/ache-forsnap-ret.ache" > "$T/ache-forsnap-ret.c"
grep -q "free(_a1->data); free(_a1); free(_a0->data); free(_a0); return _r;" "$T/ache-forsnap-ret.c" || { echo "FAIL for snapshot return frees"; exit 1; }
cc -O2 -Wall -Wextra -Werror -o "$T/ache-forsnap-ret" "$T/ache-forsnap-ret.c"
out=$("$T/ache-forsnap-ret") || { echo "FAIL for snapshot return (rc=$?)"; exit 1; }
[ "$out" = "30
30" ] || { echo "FAIL for snapshot return"; "$T/ache-forsnap-ret"; exit 1; }
check_diff "$T/ache-forsnap-ret.ache"
emit_diff "$T/ache-forsnap-ret.ache"
# the same element snapshot holds for string arrays
printf 'fn main() { let mut ws = ["red", "green", "blue", "gold"] for w in ws { print(w) remove_at(ws, 0) } print(len(ws)) }\n' > "$T/ache-forsnap-str.ache"
"$SEED" emit-c "$T/ache-forsnap-str.ache" > "$T/ache-forsnap-str.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-forsnap-str" "$T/ache-forsnap-str.c"
out=$("$T/ache-forsnap-str") || { echo "FAIL for snapshot string remove_at (rc=$?)"; exit 1; }
[ "$out" = "red
green
blue
gold
0" ] || { echo "FAIL for snapshot string remove_at"; "$T/ache-forsnap-str"; exit 1; }
check_diff "$T/ache-forsnap-str.ache"
emit_diff "$T/ache-forsnap-str.ache"
# an empty array runs the body zero times and snapshots nothing
printf 'fn main() { let mut xs = [] let mut n = 0 for x in xs { n += 1 print(x) } print(n) print(len(xs)) }\n' > "$T/ache-forsnap-empty.ache"
"$SEED" emit-c "$T/ache-forsnap-empty.ache" > "$T/ache-forsnap-empty.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-forsnap-empty" "$T/ache-forsnap-empty.c"
out=$("$T/ache-forsnap-empty") || { echo "FAIL for snapshot empty (rc=$?)"; exit 1; }
[ "$out" = "0
0" ] || { echo "FAIL for snapshot empty"; "$T/ache-forsnap-empty"; exit 1; }
check_diff "$T/ache-forsnap-empty.ache"
emit_diff "$T/ache-forsnap-empty.ache"
# env_get/env_has: missing reads as "" without trapping; env_has
# distinguishes missing from set-but-empty
printf 'fn main() { print(env_get("ACHE_TEST_SET")) print(env_has("ACHE_TEST_SET")) print(len(env_get("ACHE_TEST_EMPTY"))) print(env_has("ACHE_TEST_EMPTY")) print(len(env_get("ACHE_TEST_MISSING_XYZ"))) print(env_has("ACHE_TEST_MISSING_XYZ")) }\n' > "$T/ache-env.ache"
"$SEED" emit-c "$T/ache-env.ache" > "$T/ache-env.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-env" "$T/ache-env.c"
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
printf 'fn main() { print(arg_count()) print(arg(0) == "'"$T"'/ache-arg") print(arg(1)) print(len(arg(2))) print(arg(3)) }\n' > "$T/ache-arg.ache"
"$SEED" emit-c "$T/ache-arg.ache" > "$T/ache-arg.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-arg" "$T/ache-arg.c"
[ "$("$T/ache-arg" hello "" world)" = "4
1
hello
0
world" ] || { echo "FAIL arg builtins"; "$T/ache-arg" hello "" world; exit 1; }
printf 'fn main() { print(arg_count()) }\n' > "$T/ache-argcount.ache"
"$SEED" emit-c "$T/ache-argcount.ache" > "$T/ache-argcount.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-argcount" "$T/ache-argcount.c"
[ "$("$T/ache-argcount")" = "1" ] || { echo "FAIL arg_count with no arguments"; exit 1; }
check_diff "$T/ache-arg.ache"
emit_diff "$T/ache-arg.ache"
printf 'fn main() { print("before") print(arg(1)) print("after") }\n' > "$T/ache-argoob.ache"
"$SEED" emit-c "$T/ache-argoob.ache" > "$T/ache-argoob.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-argoob" "$T/ache-argoob.c"
rc=0; "$T/ache-argoob" > "$T/ache-argoob.out" 2> "$T/ache-argoob.err" || rc=$?
[ $rc -eq 1 ] && [ "$(cat "$T/ache-argoob.out")" = "before" ] && [ "$(cat "$T/ache-argoob.err")" = "arg index out of bounds" ] || { echo "FAIL arg past end rc=$rc"; exit 1; }
emit_diff "$T/ache-argoob.ache"
printf 'fn main() { print(arg(0 - 1)) }\n' > "$T/ache-argneg.ache"
"$SEED" emit-c "$T/ache-argneg.ache" > "$T/ache-argneg.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-argneg" "$T/ache-argneg.c"
rc=0; "$T/ache-argneg" x > "$T/ache-argneg.out" 2> "$T/ache-argneg.err" || rc=$?
[ $rc -eq 1 ] && [ ! -s "$T/ache-argneg.out" ] && [ "$(cat "$T/ache-argneg.err")" = "arg index out of bounds" ] || { echo "FAIL arg negative rc=$rc"; exit 1; }
printf 'fn main() { print(arg(arg_count())) }\n' > "$T/ache-argpast.ache"
"$SEED" emit-c "$T/ache-argpast.ache" > "$T/ache-argpast.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-argpast" "$T/ache-argpast.c"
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
printf 'fn main() { print(write_file("'"$T"'/ache-append.txt", "one\\n")) print(append_file("'"$T"'/ache-append.txt", "two\\n")) print(append_file("'"$T"'/ache-append.txt", "three\\n")) print(read_file("'"$T"'/ache-append.txt")) print(append_file("'"$T"'/ache-no-such-dir/x.txt", "x")) }\n' > "$T/ache-append.ache"
"$SEED" emit-c "$T/ache-append.ache" > "$T/ache-append.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-append" "$T/ache-append.c"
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
printf 'fn main() { print(write_bytes("'"$T"'/ache-bytes.bin", [0, 1, 255, 65, 0, 10])) print(write_bytes("'"$T"'/ache-no-such-dir/x.bin", [1])) print(write_bytes("'"$T"'/ache-empty.bin", [])) print(write_file("'"$T"'/ache-script.sh", "#!/bin/sh\\necho from-script\\n")) print(make_executable("'"$T"'/ache-script.sh")) print(make_executable("'"$T"'/ache-no-such-file")) }\n' > "$T/ache-bytes.ache"
"$SEED" emit-c "$T/ache-bytes.ache" > "$T/ache-bytes.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-bytes" "$T/ache-bytes.c"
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
out=$("$T/ache-script.sh") || { echo "FAIL make_executable did not chmod +x (rc=$?)"; exit 1; }
[ "$out" = "from-script" ] || { echo "FAIL make_executable did not chmod +x"; exit 1; }
check_diff "$T/ache-bytes.ache"
emit_diff "$T/ache-bytes.ache"
# a byte outside 0..255 is a program bug: it traps before the file
# is touched, so the previous content survives
printf 'fn main() { print(write_file("'"$T"'/ache-bytes-keep.bin", "keep")) print(write_bytes("'"$T"'/ache-bytes-keep.bin", [65, 256])) }\n' > "$T/ache-bytes-bad.ache"
"$SEED" emit-c "$T/ache-bytes-bad.ache" > "$T/ache-bytes-bad.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-bytes-bad" "$T/ache-bytes-bad.c"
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
printf 'fn main() { let mut xs = [5, -1, 3, 3, 0, 9223372036854775807 - 1, -9223372036854775807] sort(xs) for x in xs { print(x) } let mut empty = [] sort(empty) print(len(empty)) let mut one = [42] sort(one) print(one[0]) let mut ys = [3, 1, 2] let zs = ys sort(ys) print(zs[0]) print(zs[2]) }\n' > "$T/ache-sort.ache"
"$SEED" emit-c "$T/ache-sort.ache" > "$T/ache-sort.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-sort" "$T/ache-sort.c"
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
printf 'fn main() { let mut a = [] let mut x = 123456789 for i in 0..5000 { x = (x * 1103515245 + 12345) %% 2147483648 push(a, x - 1073741824) } push(a, -9223372036854775807 - 1) push(a, 9223372036854775807) push(a, 0) push(a, 0) sort(a) let mut ok = true let mut sum = 0 for i in 1..len(a) { if a[i - 1] > a[i] { ok = false } } for v in a { sum = sum + v %% 1000 } print(ok) print(a[0]) print(a[len(a) - 1]) print(sum) for n in [511, 512, 513] { let mut b = [] for i in 0..n { push(b, n - i) } sort(b) print(b[0]) print(b[n - 1]) } }\n' > "$T/ache-sortbig.ache"
"$SEED" emit-c "$T/ache-sortbig.ache" > "$T/ache-sortbig.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-sortbig" "$T/ache-sortbig.c"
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
printf 'fn main() { let mut a = [] for i in 0..1000001 { push(a, 1000001 - i) } sort(a) print(a[0]) print(a[500000]) print(a[1000000]) }\n' > "$T/ache-sortoom.ache"
"$SEED" emit-c "$T/ache-sortoom.ache" > "$T/ache-sortoom.c"
grep -q 'buf = ache_try_malloc' "$T/ache-sortoom.c" || { echo "FAIL sort aux buffer not optional"; exit 1; }
# The other fallback allocations must bypass the checked wrappers
# too: plain malloc/realloc expand to ache_xmalloc/ache_xrealloc,
# which exit before any NULL check can run.
grep -q 'buf = ache_try_malloc(n + 1)' "$T/ache-sortoom.c" || { echo "FAIL mkdir_all buffer not optional"; exit 1; }
grep -q 'nb = ache_try_realloc(buf, n + 1)' "$T/ache-sortoom.c" || { echo "FAIL read_file shrink not optional"; exit 1; }
grep -q 'nb = ache_try_realloc(buf, len + 1)' "$T/ache-sortoom.c" || { echo "FAIL read_stdin shrink not optional"; exit 1; }
cc -O2 -Wall -Wextra -Werror -o "$T/ache-sortoom" "$T/ache-sortoom.c"
if [ "$(uname -s)" = "Linux" ]; then
    out=$( (ulimit -v 16000; exec $TO "$T/ache-sortoom") ) || { echo "FAIL sort oom fallback (rc=$?)"; exit 1; }
    [ "$out" = "1
500001
1000001" ] || { echo "FAIL sort oom fallback"; exit 1; }
fi
check_diff "$T/ache-sortoom.ache"
emit_diff "$T/ache-sortoom.ache"
reject "sort string array" 'fn main() { let mut xs = ["b", "a"] sort(xs) }'
check_diff "$T/ache-reject.ache"
reject "sort immutable" 'fn main() { let xs = [2, 1] sort(xs) }'
check_diff "$T/ache-reject.ache"
reject "sort temporary" 'fn main() { sort([2, 1]) }'
check_diff "$T/ache-reject.ache"
reject "sort arity" 'fn main() { let mut xs = [2, 1] sort(xs, xs) }'
check_diff "$T/ache-reject.ache"
reject "sort int arg" 'fn main() { let mut x = 1 sort(x) }'
check_diff "$T/ache-reject.ache"
reject "sort redefinition" 'fn sort(xs: int) { } fn main() { }'
check_diff "$T/ache-reject.ache"
reject "sort is void" 'fn main() { let mut xs = [2, 1] print(sort(xs)) }'
check_diff "$T/ache-reject.ache"
# read_line keeps the trailing newline so an empty line ("\n") is
# distinct from EOF (""); read_stdin takes the rest. NUL traps.
printf 'fn main() { let a = read_line() print(len(a)) print(a) let b = read_line() print(len(b)) let c = read_stdin() print(len(c)) print(c) print(len(read_line())) }\n' > "$T/ache-stdin.ache"
"$SEED" emit-c "$T/ache-stdin.ache" > "$T/ache-stdin.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-stdin" "$T/ache-stdin.c"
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
printf 'fn main() { let a = read_line() print(a) let rest = read_file("/dev/stdin") print(len(rest)) print(rest) }\n' > "$T/ache-alias-in.ache"
"$SEED" emit-c "$T/ache-alias-in.ache" > "$T/ache-alias-in.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-alias-in" "$T/ache-alias-in.c"
out=$(printf 'line1\nrest-here\n' | "$T/ache-alias-in") || { echo "FAIL read_file /dev/stdin after read_line (rc=$?)"; exit 1; }
[ "$out" = "line1

10
rest-here" ] || { echo "FAIL read_file /dev/stdin after read_line"; exit 1; }
printf 'fn main() { print("first") print(write_file("/dev/stdout", "second\\n")) print(append_file("/dev/stderr", "to-err\\n")) print(write_bytes("/dev/stdout", [116, 104, 105, 114, 100, 10])) print("fourth") }\n' > "$T/ache-alias-out.ache"
"$SEED" emit-c "$T/ache-alias-out.ache" > "$T/ache-alias-out.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-alias-out" "$T/ache-alias-out.c"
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
printf 'fn main() { print("first") print(write_file("/dev/stderr", "second\\n")) print("third") }\n' > "$T/ache-alias-order.ache"
"$SEED" emit-c "$T/ache-alias-order.ache" > "$T/ache-alias-order.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-alias-order" "$T/ache-alias-order.c"
"$T/ache-alias-order" > "$T/ache-alias-order.txt" 2>&1
out=$(cat "$T/ache-alias-order.txt") || { echo "FAIL write_file /dev/stderr order (rc=$?)"; exit 1; }
[ "$out" = "first
second
1
third" ] || { echo "FAIL write_file /dev/stderr order"; cat "$T/ache-alias-order.txt"; exit 1; }
printf 'keep-me\n' > "$T/ache-alias-keep.txt"
printf 'fn main() { print(write_file("/dev/stdin", "boom")) print(append_file("/dev/stdin", "boom")) print(write_bytes("/dev/stdin", [66])) }\n' > "$T/ache-alias-wrong.ache"
"$SEED" emit-c "$T/ache-alias-wrong.ache" > "$T/ache-alias-wrong.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-alias-wrong" "$T/ache-alias-wrong.c"
out=$("$T/ache-alias-wrong" < "$T/ache-alias-keep.txt") || { echo "FAIL write /dev/stdin refused (rc=$?)"; exit 1; }
[ "$out" = "0
0
0" ] || { echo "FAIL write /dev/stdin refused"; exit 1; }
out=$(cat "$T/ache-alias-keep.txt") || { echo "FAIL write /dev/stdin truncated input (rc=$?)"; exit 1; }
[ "$out" = "keep-me" ] || { echo "FAIL write /dev/stdin truncated input"; exit 1; }
printf 'fn main() { print(read_file("/dev/stdout")) }\n' > "$T/ache-alias-rdout.ache"
"$SEED" emit-c "$T/ache-alias-rdout.ache" > "$T/ache-alias-rdout.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-alias-rdout" "$T/ache-alias-rdout.c"
expect_fail 2 "read_file /dev/stdout" "$T/ache-alias-rdout" > "$T/ache-alias-rdout.txt" 2>/dev/null
# On a terminal, Ctrl-D ends one read_line; it must not poison later
# reads (EOF flag cleared). Needs a pty, so drive it with python3
# when available: lengths must come out 4, 0, 4.
if command -v python3 > /dev/null 2>&1; then
printf 'fn main() { print(len(read_line())) print(len(read_line())) print(len(read_line())) }\n' > "$T/ache-tty.ache"
"$SEED" emit-c "$T/ache-tty.ache" > "$T/ache-tty.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-tty" "$T/ache-tty.c"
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
printf 'fn main() { print(join(list_dir("'"$T"'/ache-dirtest"), ",")) print(len(list_dir("'"$T"'/ache-dirtest/sub"))) }\n' > "$T/ache-listdir.ache"
"$SEED" emit-c "$T/ache-listdir.ache" > "$T/ache-listdir.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-listdir" "$T/ache-listdir.c"
out=$("$T/ache-listdir") || { echo "FAIL list_dir (rc=$?)"; exit 1; }
[ "$out" = ".hidden,a.txt,b.txt,sub
0" ] || { echo "FAIL list_dir"; exit 1; }
printf 'fn main() { print(len(list_dir("'"$T"'/ache-no-such-dir-xyz"))) }\n' > "$T/ache-listdir.ache"
"$SEED" emit-c "$T/ache-listdir.ache" > "$T/ache-listdir.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-listdir" "$T/ache-listdir.c"
rc=0; err=$("$T/ache-listdir" 2>&1 >/dev/null) || rc=$?
[ $rc -eq 2 ] && [ "$err" = "cannot open directory $T/ache-no-such-dir-xyz" ] || { echo "FAIL list_dir missing rc=$rc err=$err"; exit 1; }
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
printf 'fn main() { print("[" + path_join("a", "b") + "]") print("[" + path_join("a//", "b") + "]") print("[" + path_join("/", "b") + "]") print("[" + path_join("a", "/b") + "]") print("[" + path_join("", "b") + "]") print("[" + path_join("a", "") + "]") print("[" + path_join("", "") + "]") print("[" + path_dir("a/b.txt") + "]") print("[" + path_dir("b.txt") + "]") print("[" + path_dir("/b.txt") + "]") print("[" + path_dir("a/b/") + "]") print("[" + path_dir("a//b") + "]") print("[" + path_dir("/") + "]") print("[" + path_dir("") + "]") print("[" + path_base("a/b.txt") + "]") print("[" + path_base("a/b/") + "]") print("[" + path_base("/") + "]") print("[" + path_base("") + "]") }\n' > "$T/ache-path.ache"
"$SEED" emit-c "$T/ache-path.ache" > "$T/ache-path.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-path" "$T/ache-path.c"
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
printf 'fn main() { print("[" + path_ext("a/b.tar.gz") + "]") print("[" + path_stem("a/b.tar.gz") + "]") print("[" + path_ext(".gitignore") + "]") print("[" + path_stem(".gitignore") + "]") print("[" + path_ext("a/.hidden.txt") + "]") print("[" + path_stem("a/.hidden.txt") + "]") print("[" + path_ext("b.") + "]") print("[" + path_stem("b.") + "]") print("[" + path_ext("a.b/c") + "]") print("[" + path_ext("..") + "]") print("[" + path_stem("..") + "]") print("[" + path_ext("/") + "]") print("[" + path_stem("a/b/") + "]") }\n' > "$T/ache-ext.ache"
"$SEED" emit-c "$T/ache-ext.ache" > "$T/ache-ext.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-ext" "$T/ache-ext.c"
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
printf 'fn main() { let bs = to_bytes("Hi") print(len(bs)) print(bs[0]) print(bs[1]) print(from_bytes(bs)) print(len(to_bytes(""))) print("[" + from_bytes([]) + "]") let hi = to_bytes(chr(200) + chr(255)) print(hi[0]) print(hi[1]) print(len(from_bytes(hi))) let mut grown = to_bytes("A") push(grown, 66) print(from_bytes(grown)) }\n' > "$T/ache-tobytes.ache"
"$SEED" emit-c "$T/ache-tobytes.ache" > "$T/ache-tobytes.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-tobytes" "$T/ache-tobytes.c"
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
    "$SEED" emit-c "$T/ache-tobytesbad.ache" > "$T/ache-tobytesbad.c"
    cc -O2 -Wall -Wextra -Werror -o "$T/ache-tobytesbad" "$T/ache-tobytesbad.c"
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
printf 'fn main() { print(file_exists("'"$T"'/ache-probe-dir/f.txt")) print(is_dir("'"$T"'/ache-probe-dir/f.txt")) print(file_exists("'"$T"'/ache-probe-dir")) print(is_dir("'"$T"'/ache-probe-dir")) print(file_exists("'"$T"'/ache-no-such-path-xyz")) print(is_dir("'"$T"'/ache-no-such-path-xyz")) print(file_exists("")) }\n' > "$T/ache-probe.ache"
"$SEED" emit-c "$T/ache-probe.ache" > "$T/ache-probe.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-probe" "$T/ache-probe.c"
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
printf 'fn main() { print(is_file("'"$T"'/ache-isfile/f.txt")) print(is_file("'"$T"'/ache-isfile")) print(is_file("'"$T"'/ache-isfile/pipe")) print(is_file("'"$T"'/ache-isfile/link")) print(is_file("'"$T"'/ache-isfile/broken")) print(is_file("'"$T"'/ache-no-such-path-xyz")) print(is_file("")) }\n' > "$T/ache-isfile.ache"
"$SEED" emit-c "$T/ache-isfile.ache" > "$T/ache-isfile.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-isfile-bin" "$T/ache-isfile.c"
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
printf 'fn main() { print(file_readable("'"$T"'/ache-isfile/f.txt")) print(file_readable("'"$T"'/ache-isfile")) print(file_readable("'"$T"'/ache-isfile/link")) print(file_readable("'"$T"'/ache-isfile/broken")) print(file_readable("'"$T"'/ache-no-such-path-xyz")) print(file_readable("")) }\n' > "$T/ache-freadable.ache"
"$SEED" emit-c "$T/ache-freadable.ache" > "$T/ache-freadable.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-freadable-bin" "$T/ache-freadable.c"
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
printf 'fn main() { print(file_size("'"$T"'/ache-isfile/five.txt")) print(file_size("'"$T"'/ache-isfile/empty.txt")) print(file_size("'"$T"'/ache-isfile/link")) print(file_size("'"$T"'/ache-isfile")) print(file_size("'"$T"'/ache-isfile/pipe")) print(file_size("'"$T"'/ache-isfile/broken")) print(file_size("'"$T"'/ache-no-such-path-xyz")) print(file_size("")) }\n' > "$T/ache-fsize.ache"
"$SEED" emit-c "$T/ache-fsize.ache" > "$T/ache-fsize.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-fsize-bin" "$T/ache-fsize.c"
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
reject "let shadows builtin" 'fn main() { let mkdir = 1 print(mkdir) }'
check_diff "$T/ache-reject.ache"
reject "param shadows builtin" 'fn f(len: int) -> int { return len } fn main() { print(f(3)) }'
check_diff "$T/ache-reject.ache"
reject "for shadows builtin" 'fn main() { for print in 0..2 { print(print) } }'
check_diff "$T/ache-reject.ache"
reject "match bind shadows builtin" 'enum E { A(int), B } fn main() { let e = E.A(1) print(match e { E.A(str) => str, E.B => 0 }) }'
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
reject "enum named float" 'enum float { A B } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
printf 'enum len { A(int), B } fn main() { let e = len.A(7) print(match e { len.A(v) => v, len.B => 0 }) print(len("abc")) }\n' > "$T/ache-enum-builtin.ache"
check_diff "$T/ache-enum-builtin.ache"
emit_diff "$T/ache-enum-builtin.ache"
"$SEED" emit-c "$T/ache-enum-builtin.ache" > "$T/ache-enum-builtin.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-enum-builtin" "$T/ache-enum-builtin.c"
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
printf 'fn main() { print(mkdir("'"$T"'/ache-fsops")) print(mkdir("'"$T"'/ache-fsops")) print(mkdir("'"$T"'/ache-fsops/a/b")) print(is_dir("'"$T"'/ache-fsops")) print(write_file("'"$T"'/ache-fsops/f.txt", "x")) print(remove_file("'"$T"'/ache-fsops")) print(remove_file("'"$T"'/ache-fsops/f.txt")) print(remove_file("'"$T"'/ache-fsops/f.txt")) print(remove_file("'"$T"'/ache-fsops-link")) print(read_file("'"$T"'/ache-fsops-target.txt")) print(mkdir("")) print(remove_file("")) }\n' > "$T/ache-fsops.ache"
"$SEED" emit-c "$T/ache-fsops.ache" > "$T/ache-fsops.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-fsops-bin" "$T/ache-fsops.c"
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
printf 'fn main() { print(mkdir_all("'"$T"'/ache-mkall/a/b/c")) print(mkdir_all("'"$T"'/ache-mkall/a/b/c")) print(is_dir("'"$T"'/ache-mkall/a/b/c")) print(mkdir_all("'"$T"'/ache-mkall/a/b/c/")) print(mkdir_all("'"$T"'/ache-mkall/x//y")) print(mkdir_all("")) print(mkdir_all(".")) print(mkdir_all("/")) print(mkdir_all("'"$T"'/ache-mkall-file")) print(mkdir_all("'"$T"'/ache-mkall-file/sub")) print(mkdir_all("'"$T"'/ache-mkall-link/sub")) print(is_dir("'"$T"'/ache-mkall-real/sub")) print(mkdir_all("'"$T"'/ache-mkall-broken")) print(mkdir_all("'"$T"'/ache-mkall-broken/sub")) print(mkdir_all("'"$T"'/ache-mkall/a/./d")) }\n' > "$T/ache-mkall.ache"
"$SEED" emit-c "$T/ache-mkall.ache" > "$T/ache-mkall.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-mkall-bin" "$T/ache-mkall.c"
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
printf 'fn main() { print(rename_file("'"$T"'/ache-rename/a.txt", "'"$T"'/ache-rename/b.txt")) print(read_file("'"$T"'/ache-rename/b.txt")) print(file_exists("'"$T"'/ache-rename/a.txt")) print(rename_file("'"$T"'/ache-rename/sub", "'"$T"'/ache-rename/sub2")) print(is_dir("'"$T"'/ache-rename/sub")) print(rename_file("'"$T"'/ache-rename/b.txt", "'"$T"'/ache-rename/sub")) print(rename_file("'"$T"'/ache-rename-link", "'"$T"'/ache-rename/link2")) print(read_file("'"$T"'/ache-rename/link2")) print(rename_file("'"$T"'/ache-rename-broken", "'"$T"'/ache-rename/broken2")) print(remove_file("'"$T"'/ache-rename/broken2")) print(rename_file("'"$T"'/ache-rename/missing.txt", "'"$T"'/ache-rename/c.txt")) print(rename_file("", "'"$T"'/ache-rename/c.txt")) print(rename_file("'"$T"'/ache-rename/b.txt", "")) }\n' > "$T/ache-rename.ache"
"$SEED" emit-c "$T/ache-rename.ache" > "$T/ache-rename.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-rename-bin" "$T/ache-rename.c"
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
printf 'fn main() { print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/dst.bin")) print(file_size("'"$T"'/ache-copy/dst.bin")) print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/src.bin")) print(file_size("'"$T"'/ache-copy/src.bin")) print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/src-hard")) print(copy_file("'"$T"'/ache-copy/big.bin", "'"$T"'/ache-copy/big2.bin")) print(file_size("'"$T"'/ache-copy/big2.bin")) print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/existing.bin")) print(file_size("'"$T"'/ache-copy/existing.bin")) print(copy_file("'"$T"'/ache-copy/src-link", "'"$T"'/ache-copy/dst2.bin")) print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/dst-link")) print(file_size("'"$T"'/ache-copy/target.bin")) print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/broken-link")) print(file_size("'"$T"'/ache-copy/broken-target.bin")) print(copy_file("'"$T"'/ache-copy/missing.bin", "'"$T"'/ache-copy/x.bin")) print(file_exists("'"$T"'/ache-copy/x.bin")) print(copy_file("'"$T"'/ache-copy/sub", "'"$T"'/ache-copy/x.bin")) print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/sub")) print(copy_file("'"$T"'/ache-copy/pipe", "'"$T"'/ache-copy/x.bin")) print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/pipe")) print(copy_file("/dev/null", "'"$T"'/ache-copy/x.bin")) print(copy_file("'"$T"'/ache-copy/src.bin", "/dev/null")) print(copy_file("/dev/stdin", "'"$T"'/ache-copy/x.bin")) print(copy_file("'"$T"'/ache-copy/src.bin", "/dev/stdout")) print(copy_file("", "'"$T"'/ache-copy/x.bin")) print(copy_file("'"$T"'/ache-copy/src.bin", "")) print(copy_file("'"$T"'/ache-copy/src.bin", "'"$T"'/ache-copy/no-dir/x.bin")) }\n' > "$T/ache-copy.ache"
"$SEED" emit-c "$T/ache-copy.ache" > "$T/ache-copy.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-copy-bin" "$T/ache-copy.c"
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
"$SEED" emit-c "$T/ache-copy-partial.ache" > "$T/ache-copy-partial.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-copy-partial" "$T/ache-copy-partial.c"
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
printf 'fn main() { let bs = read_bytes("'"$T"'/ache-fsbytes/data.bin") print(len(bs)) for b in bs { print(b) } print(len(read_bytes("'"$T"'/ache-fsbytes/empty.bin"))) print(write_bytes("'"$T"'/ache-fsbytes/copy.bin", bs)) print(len(read_bytes("'"$T"'/ache-fsbytes/copy.bin"))) print(read_bytes("'"$T"'/ache-fsbytes/copy.bin")[3]) let mut big = [] for i in 0..10000 { push(big, i %% 256) } print(write_bytes("'"$T"'/ache-fsbytes/big.bin", big)) let back = read_bytes("'"$T"'/ache-fsbytes/big.bin") print(len(back)) let mut sum = 0 for b in back { sum = sum + b } print(sum) print(back[9999]) print(remove_dir("'"$T"'/ache-fsbytes")) print(remove_dir("'"$T"'/ache-fsbytes/data.bin")) print(remove_dir("'"$T"'/ache-fsbytes/dirlink")) print(remove_dir("'"$T"'/ache-fsbytes/missing")) print(remove_dir("")) print(remove_dir("'"$T"'/ache-fsbytes/sub")) print(remove_dir("'"$T"'/ache-fsbytes/sub")) print(is_dir("'"$T"'/ache-fsbytes/sub")) }\n' > "$T/ache-fsbytes.ache"
"$SEED" emit-c "$T/ache-fsbytes.ache" > "$T/ache-fsbytes.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-fsbytes-bin" "$T/ache-fsbytes.c"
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
"$SEED" emit-c "$T/ache-readbytes-missing.ache" > "$T/ache-readbytes-missing.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-readbytes-missing" "$T/ache-readbytes-missing.c"
expect_fail 2 "read_bytes missing" "$T/ache-readbytes-missing" 2>/dev/null
printf 'fn main() { print(len(read_bytes("'"$T"'/ache-fsbytes"))) }\n' > "$T/ache-readbytes-dir.ache"
"$SEED" emit-c "$T/ache-readbytes-dir.ache" > "$T/ache-readbytes-dir.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-readbytes-dir" "$T/ache-readbytes-dir.c"
expect_fail 2 "read_bytes directory" "$T/ache-readbytes-dir" 2>/dev/null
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
reject "let shadows remove_dir" 'fn main() { let remove_dir = 1 print(remove_dir) }'
check_diff "$T/ache-reject.ache"
# now_ms is wall-clock epoch ms; monotonic_ms never goes backwards;
# sleep_ms waits at least roughly the requested time (lower bound
# only, scheduling may overshoot) and traps on a negative duration.
printf 'fn main() { print(now_ms() > 1700000000000) let a = monotonic_ms() sleep_ms(20) let b = monotonic_ms() print(b >= a) print(b - a >= 10) }\n' > "$T/ache-time.ache"
"$SEED" emit-c "$T/ache-time.ache" > "$T/ache-time.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-time" "$T/ache-time.c"
out=$("$T/ache-time") || { echo "FAIL time builtins (rc=$?)"; exit 1; }
[ "$out" = "1
1
1" ] || { echo "FAIL time builtins"; exit 1; }
check_diff "$T/ache-time.ache"
emit_diff "$T/ache-time.ache"
printf 'fn main() { sleep_ms(-1) }\n' > "$T/ache-sleepneg.ache"
"$SEED" emit-c "$T/ache-sleepneg.ache" > "$T/ache-sleepneg.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-sleepneg" "$T/ache-sleepneg.c"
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
printf 'fn main() { print(abs(-7)) print(abs(7)) print(abs(-2.5)) print(abs(-0.0)) print(min(3, 9)) print(max(3, 9)) print(min(2.5, 1.5)) print(max(2.5, 1.5)) let nan = 0.0 / 0.0 print(min(nan, 1.0) != min(nan, 1.0)) print(max(1.0, nan) != max(1.0, nan)) print(abs(nan) != abs(nan)) }\n' > "$T/ache-absminmax.ache"
"$SEED" emit-c "$T/ache-absminmax.ache" > "$T/ache-absminmax.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-absminmax" "$T/ache-absminmax.c"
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
printf 'fn main() { print(str_float(min(-0.0, 0.0))) print(str_float(min(0.0, -0.0))) print(str_float(max(-0.0, 0.0))) print(str_float(max(0.0, -0.0))) print(str_float(min(-0.0, -0.0))) print(str_float(max(0.0, 0.0))) }\n' > "$T/ache-minmaxzero.ache"
"$SEED" emit-c "$T/ache-minmaxzero.ache" > "$T/ache-minmaxzero.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-minmaxzero" "$T/ache-minmaxzero.c"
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
"$SEED" emit-c "$T/ache-absmin.ache" > "$T/ache-absmin.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-absmin" "$T/ache-absmin.c"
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
printf 'fn main() { print(gcd(12, 18)) print(gcd(-12, 18)) print(gcd(12, -18)) print(gcd(0, 5)) print(gcd(5, 0)) print(gcd(0, 0)) print(gcd(17, 5)) print(gcd(1071, 462)) print(gcd(-9223372036854775807 - 1, 2)) print(gcd(-9223372036854775807 - 1, 4611686018427387904)) print(lcm(4, 6)) print(lcm(-4, 6)) print(lcm(0, 5)) print(lcm(5, 0)) print(lcm(0, 0)) print(lcm(21, 6)) print(lcm(4611686018427387904, 2)) print(lcm(3037000499, 3037000500)) }\n' > "$T/ache-gcdlcm.ache"
"$SEED" emit-c "$T/ache-gcdlcm.ache" > "$T/ache-gcdlcm.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-gcdlcm" "$T/ache-gcdlcm.c"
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
    "$SEED" emit-c "$T/ache-gcdlcm-bad.ache" > "$T/ache-gcdlcm-bad.c"
    cc -O2 -Wall -Wextra -Werror -o "$T/ache-gcdlcm-bad" "$T/ache-gcdlcm-bad.c"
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
reject "let shadows gcd" 'fn main() { let gcd = 1 print(gcd) }'
check_diff "$T/ache-reject.ache"
# sort_strings sorts a string array in place in byte order;
# reverse reverses either array kind in place. Both need a mutable
# place, like sort.
printf 'fn main() { let mut ws = ["pear", "Apple", "apple", "pear", ""] sort_strings(ws) print(join(ws, "|")) let mut one = ["x"] sort_strings(one) print(join(one, "|")) let mut xs = [1, 2, 3, 4] reverse(xs) print(xs[0]) print(xs[3]) let mut ys = [1, 2, 3] reverse(ys) print(ys[0]) print(ys[1]) print(ys[2]) reverse(ws) print(join(ws, "|")) }\n' > "$T/ache-sortrev.ache"
"$SEED" emit-c "$T/ache-sortrev.ache" > "$T/ache-sortrev.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-sortrev" "$T/ache-sortrev.c"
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
reject "sort_strings int array" 'fn main() { let mut xs = [2, 1] sort_strings(xs) }'
check_diff "$T/ache-reject.ache"
reject "sort_strings immutable" 'fn main() { let ws = ["b", "a"] sort_strings(ws) }'
check_diff "$T/ache-reject.ache"
reject "reverse immutable" 'fn main() { let xs = [1, 2] reverse(xs) }'
check_diff "$T/ache-reject.ache"
reject "reverse string" 'fn main() { let mut s = "ab" reverse(s) }'
check_diff "$T/ache-reject.ache"
reject "reverse is void" 'fn main() { let mut xs = [1] print(reverse(xs)) }'
check_diff "$T/ache-reject.ache"
reject "sort_strings redefinition" 'fn sort_strings(xs: int) { } fn main() { }'
check_diff "$T/ache-reject.ache"
# Past the radix threshold the decorated sort must agree with
# strcmp order exactly: short keys, a 2000-string run sharing a
# long prefix, 1000 duplicates, the empty string, and strings
# straddling the eight-byte chunk boundary; map_keys shares it
printf 'fn main() { let mut ws = [\"\"] print(len(pop(ws))) let mut x = 987654321 for i in 0..5000 { x = (x * 1103515245 + 12345) %% 2147483648 push(ws, \"key\" + str(x %% 100000)) } for i in 0..2000 { x = (x * 1103515245 + 12345) %% 2147483648 push(ws, \"common-prefix-group-\" + str(x %% 1000)) } for i in 0..1000 { push(ws, \"same-string-value\") } push(ws, \"\") push(ws, \"a\") push(ws, \"aaaaaaaa\") push(ws, \"aaaaaaaaa\") push(ws, \"aaaaaaa\") sort_strings(ws) print(len(ws)) print(ws[0]) print(ws[1]) print(ws[4000]) print(ws[len(ws) - 1]) let joined = join(ws, \",\") print(len(joined)) let mut sum = 0 for i in 0..len(joined) { sum = sum + byte_at(joined, i) * (i %% 251 + 1) } print(sum) reverse(ws) sort_strings(ws) print(join(ws, \",\") == joined) let mut m = map_new() for i in 0..5000 { map_set(m, \"k\" + str(i * 7919 %% 5000), i) } let keys = map_keys(m) print(len(keys)) print(keys[0]) print(keys[len(keys) - 1]) print(len(join(keys, \",\"))) }\n' > "$T/ache-sortstr-big.ache"
"$SEED" emit-c "$T/ache-sortstr-big.ache" > "$T/ache-sortstr-big.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-sortstr-big" "$T/ache-sortstr-big.c"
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
# pop removes and returns the last element of either array kind;
# the element type follows the array, and an empty array traps
# like an out-of-bounds index. It needs a mutable place, like push.
printf 'fn main() { let mut xs = [1, 2, 3] print(pop(xs)) print(len(xs)) print(pop(xs) + pop(xs)) push(xs, 9) print(pop(xs)) let mut ws = ["a", "b"] print(pop(ws)) print(join(ws, "|")) let mut one = [7] print(pop(one)) print(len(one)) }\n' > "$T/ache-pop.ache"
"$SEED" emit-c "$T/ache-pop.ache" > "$T/ache-pop.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-pop" "$T/ache-pop.c"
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
printf 'fn main() { let mut xs = [1] print(pop(xs)) print(pop(xs)) }\n' > "$T/ache-pop-empty.ache"
"$SEED" emit-c "$T/ache-pop-empty.ache" > "$T/ache-pop-empty.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-pop-empty" "$T/ache-pop-empty.c"
if "$T/ache-pop-empty" > /dev/null 2> "$T/ache-pop-empty.err"; then echo "FAIL pop empty ran"; exit 1; fi
grep -q "pop from empty array" "$T/ache-pop-empty.err" || { echo "FAIL pop empty message"; exit 1; }
emit_diff "$T/ache-pop-empty.ache"
reject "pop immutable" 'fn main() { let xs = [1, 2] print(pop(xs)) }'
check_diff "$T/ache-reject.ache"
reject "pop string" 'fn main() { let mut s = "ab" print(pop(s)) }'
check_diff "$T/ache-reject.ache"
reject "pop arity" 'fn main() { let mut xs = [1] print(pop(xs, xs)) }'
check_diff "$T/ache-reject.ache"
reject "pop redefinition" 'fn pop(xs: int) -> int { return xs } fn main() { }'
check_diff "$T/ache-reject.ache"
# remove_at removes and returns element i of either array kind,
# shifting the tail left; the element type follows the array and
# an out-of-bounds index traps like a plain index. Mutable only.
printf 'fn main() { let mut xs = [10, 20, 30, 40] print(remove_at(xs, 1)) print(len(xs)) print(xs[0] + xs[1] + xs[2]) print(remove_at(xs, 0)) print(remove_at(xs, len(xs) - 1)) print(len(xs)) let mut ws = ["a", "b", "c"] print(remove_at(ws, 2)) print(join(ws, "|")) let mut ys = [1, 2, 3] print(remove_at(ys, pop(ys) - 3)) print(len(ys)) }\n' > "$T/ache-remove-at.ache"
"$SEED" emit-c "$T/ache-remove-at.ache" > "$T/ache-remove-at.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-remove-at" "$T/ache-remove-at.c"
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
printf 'fn main() { let mut xs = [1, 2] print(remove_at(xs, 2)) }\n' > "$T/ache-remove-at-oob.ache"
"$SEED" emit-c "$T/ache-remove-at-oob.ache" > "$T/ache-remove-at-oob.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-remove-at-oob" "$T/ache-remove-at-oob.c"
if "$T/ache-remove-at-oob" > /dev/null 2> "$T/ache-remove-at-oob.err"; then echo "FAIL remove_at oob ran"; exit 1; fi
grep -q "index out of bounds: 2 (len 2)" "$T/ache-remove-at-oob.err" || { echo "FAIL remove_at oob message"; exit 1; }
emit_diff "$T/ache-remove-at-oob.ache"
printf 'fn main() { let mut xs = [1, 2] print(remove_at(xs, 0 - 1)) }\n' > "$T/ache-remove-at-neg.ache"
"$SEED" emit-c "$T/ache-remove-at-neg.ache" > "$T/ache-remove-at-neg.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-remove-at-neg" "$T/ache-remove-at-neg.c"
if "$T/ache-remove-at-neg" > /dev/null 2>&1; then echo "FAIL remove_at negative ran"; exit 1; fi
emit_diff "$T/ache-remove-at-neg.ache"
reject "remove_at immutable" 'fn main() { let xs = [1, 2] print(remove_at(xs, 0)) }'
check_diff "$T/ache-reject.ache"
reject "remove_at string" 'fn main() { let mut s = "ab" print(remove_at(s, 0)) }'
check_diff "$T/ache-reject.ache"
reject "remove_at index type" 'fn main() { let mut xs = [1] print(remove_at(xs, "0")) }'
check_diff "$T/ache-reject.ache"
reject "remove_at arity" 'fn main() { let mut xs = [1] print(remove_at(xs)) }'
check_diff "$T/ache-reject.ache"
reject "remove_at redefinition" 'fn remove_at(xs: int, i: int) -> int { return i } fn main() { }'
check_diff "$T/ache-reject.ache"
# insert puts a value at index i (0..len) in either array kind,
# shifting the tail right and growing past capacity; i == len
# appends and anything past it traps. Mutable place, like push.
printf 'fn main() { let mut xs = [10, 30] insert(xs, 1, 20) insert(xs, 0, 0) insert(xs, len(xs), 40) print(len(xs)) print(xs[0] + xs[1] + xs[2] + xs[3] + xs[4]) let mut ys = [1] let mut i = 0 while i < 20 { insert(ys, 0, i) i = i + 1 } print(len(ys)) print(ys[0]) print(ys[20]) let mut ws = ["a", "c"] insert(ws, 1, "b") print(join(ws, "|")) let mut zs = [5, 6, 7] insert(zs, 1, pop(zs)) print(zs[0] + zs[1] + zs[2]) print(len(zs)) }\n' > "$T/ache-insert.ache"
"$SEED" emit-c "$T/ache-insert.ache" > "$T/ache-insert.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-insert" "$T/ache-insert.c"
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
printf 'fn main() { let mut xs = [1, 2] insert(xs, 3, 9) }\n' > "$T/ache-insert-oob.ache"
"$SEED" emit-c "$T/ache-insert-oob.ache" > "$T/ache-insert-oob.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-insert-oob" "$T/ache-insert-oob.c"
if "$T/ache-insert-oob" > /dev/null 2> "$T/ache-insert-oob.err"; then echo "FAIL insert oob ran"; exit 1; fi
grep -q "index out of bounds: 3 (len 2)" "$T/ache-insert-oob.err" || { echo "FAIL insert oob message"; exit 1; }
emit_diff "$T/ache-insert-oob.ache"
printf 'fn main() { let mut xs = [1, 2] insert(xs, 0 - 1, 9) }\n' > "$T/ache-insert-neg.ache"
"$SEED" emit-c "$T/ache-insert-neg.ache" > "$T/ache-insert-neg.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-insert-neg" "$T/ache-insert-neg.c"
if "$T/ache-insert-neg" > /dev/null 2>&1; then echo "FAIL insert negative ran"; exit 1; fi
emit_diff "$T/ache-insert-neg.ache"
# A huge constant index must still compile -Werror clean and trap
# at run time, not fail the C compile (gcc alloc-size analysis).
printf 'fn main() { let mut xs = [1] insert(xs, 9223372036854775807, 9) }\n' > "$T/ache-insert-huge.ache"
"$SEED" emit-c "$T/ache-insert-huge.ache" > "$T/ache-insert-huge.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-insert-huge" "$T/ache-insert-huge.c"
if "$T/ache-insert-huge" > /dev/null 2> "$T/ache-insert-huge.err"; then echo "FAIL insert huge ran"; exit 1; fi
grep -q "index out of bounds: 9223372036854775807 (len 1)" "$T/ache-insert-huge.err" || { echo "FAIL insert huge message"; exit 1; }
emit_diff "$T/ache-insert-huge.ache"
reject "insert immutable" 'fn main() { let xs = [1, 2] insert(xs, 0, 9) }'
check_diff "$T/ache-reject.ache"
reject "insert string" 'fn main() { let mut s = "ab" insert(s, 0, 9) }'
check_diff "$T/ache-reject.ache"
reject "insert index type" 'fn main() { let mut xs = [1] insert(xs, "0", 9) }'
check_diff "$T/ache-reject.ache"
reject "insert value type" 'fn main() { let mut xs = [1] insert(xs, 0, "9") }'
check_diff "$T/ache-reject.ache"
reject "insert string value type" 'fn main() { let mut ws = ["a"] insert(ws, 0, 9) }'
check_diff "$T/ache-reject.ache"
reject "insert arity" 'fn main() { let mut xs = [1] insert(xs, 0) }'
check_diff "$T/ache-reject.ache"
reject "insert is void" 'fn main() { let mut xs = [1] print(insert(xs, 0, 9)) }'
check_diff "$T/ache-reject.ache"
reject "insert redefinition" 'fn insert(xs: int, i: int, v: int) { } fn main() { }'
check_diff "$T/ache-reject.ache"
# clear empties either array kind but keeps it usable; the
# capacity stays, so refilling a reused buffer does not regrow.
printf 'fn main() { let mut xs = [1, 2, 3] clear(xs) print(len(xs)) push(xs, 9) print(xs[0]) clear(xs) clear(xs) print(len(xs)) let mut ws = ["a", "b"] clear(ws) print(len(ws)) push(ws, "z") print(join(ws, "|")) }\n' > "$T/ache-clear.ache"
"$SEED" emit-c "$T/ache-clear.ache" > "$T/ache-clear.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-clear" "$T/ache-clear.c"
out=$("$T/ache-clear") || { echo "FAIL clear (rc=$?)"; exit 1; }
[ "$out" = "0
9
0
0
z" ] || { echo "FAIL clear"; "$T/ache-clear"; exit 1; }
check_diff "$T/ache-clear.ache"
emit_diff "$T/ache-clear.ache"
reject "clear immutable" 'fn main() { let xs = [1, 2] clear(xs) }'
check_diff "$T/ache-reject.ache"
reject "clear string" 'fn main() { let mut s = "ab" clear(s) }'
check_diff "$T/ache-reject.ache"
reject "clear arity" 'fn main() { let mut xs = [1] clear(xs, xs) }'
check_diff "$T/ache-reject.ache"
reject "clear is void" 'fn main() { let mut xs = [1] print(clear(xs)) }'
check_diff "$T/ache-reject.ache"
reject "clear redefinition" 'fn clear(xs: int) { } fn main() { }'
check_diff "$T/ache-reject.ache"
# truncate drops the tail past n in either array kind, keeping
# the array usable; n outside 0..len traps. Mutable place.
printf 'fn main() { let mut xs = [1, 2, 3, 4] truncate(xs, 2) print(len(xs)) print(xs[0] + xs[1]) truncate(xs, 2) print(len(xs)) push(xs, 9) print(xs[2]) truncate(xs, 0) print(len(xs)) let mut ws = ["a", "b", "c"] truncate(ws, 1) print(join(ws, "|")) let mut zs = [5, 6, 7] truncate(zs, pop(zs) - 5) print(len(zs)) print(zs[0] + zs[1]) }\n' > "$T/ache-truncate.ache"
"$SEED" emit-c "$T/ache-truncate.ache" > "$T/ache-truncate.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-truncate" "$T/ache-truncate.c"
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
printf 'fn main() { let mut xs = [1, 2] truncate(xs, 3) }\n' > "$T/ache-truncate-oob.ache"
"$SEED" emit-c "$T/ache-truncate-oob.ache" > "$T/ache-truncate-oob.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-truncate-oob" "$T/ache-truncate-oob.c"
if "$T/ache-truncate-oob" > /dev/null 2> "$T/ache-truncate-oob.err"; then echo "FAIL truncate oob ran"; exit 1; fi
grep -q "truncate out of bounds: 3 (len 2)" "$T/ache-truncate-oob.err" || { echo "FAIL truncate oob message"; exit 1; }
emit_diff "$T/ache-truncate-oob.ache"
printf 'fn main() { let mut xs = [1, 2] truncate(xs, 0 - 1) }\n' > "$T/ache-truncate-neg.ache"
"$SEED" emit-c "$T/ache-truncate-neg.ache" > "$T/ache-truncate-neg.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-truncate-neg" "$T/ache-truncate-neg.c"
if "$T/ache-truncate-neg" > /dev/null 2>&1; then echo "FAIL truncate negative ran"; exit 1; fi
emit_diff "$T/ache-truncate-neg.ache"
reject "truncate immutable" 'fn main() { let xs = [1, 2] truncate(xs, 1) }'
check_diff "$T/ache-reject.ache"
reject "truncate string" 'fn main() { let mut s = "ab" truncate(s, 1) }'
check_diff "$T/ache-reject.ache"
reject "truncate length type" 'fn main() { let mut xs = [1] truncate(xs, "1") }'
check_diff "$T/ache-reject.ache"
reject "truncate arity" 'fn main() { let mut xs = [1] truncate(xs) }'
check_diff "$T/ache-reject.ache"
reject "truncate is void" 'fn main() { let mut xs = [1] print(truncate(xs, 0)) }'
check_diff "$T/ache-reject.ache"
reject "truncate redefinition" 'fn truncate(xs: int, n: int) { } fn main() { }'
check_diff "$T/ache-reject.ache"
# swap exchanges two elements of either array kind; either
# index outside 0..len traps and i == j is a no-op. Mutable place.
printf 'fn main() { let mut xs = [10, 20, 30] swap(xs, 0, 2) print(xs[0]) print(xs[2]) swap(xs, 1, 1) print(xs[1]) let mut ws = ["a", "b", "c"] swap(ws, 0, 1) print(join(ws, "|")) let mut zs = [10, 20, 30, 40] swap(zs, 0, pop(zs) - 38) print(zs[0]) print(zs[2]) print(len(zs)) }\n' > "$T/ache-swap.ache"
"$SEED" emit-c "$T/ache-swap.ache" > "$T/ache-swap.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-swap" "$T/ache-swap.c"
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
printf 'fn main() { let mut xs = [1, 2] swap(xs, 0, 2) }\n' > "$T/ache-swap-oob.ache"
"$SEED" emit-c "$T/ache-swap-oob.ache" > "$T/ache-swap-oob.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-swap-oob" "$T/ache-swap-oob.c"
if "$T/ache-swap-oob" > /dev/null 2> "$T/ache-swap-oob.err"; then echo "FAIL swap oob ran"; exit 1; fi
grep -q "index out of bounds: 2 (len 2)" "$T/ache-swap-oob.err" || { echo "FAIL swap oob message"; exit 1; }
emit_diff "$T/ache-swap-oob.ache"
printf 'fn main() { let mut xs = [1, 2] swap(xs, 0 - 1, 1) }\n' > "$T/ache-swap-neg.ache"
"$SEED" emit-c "$T/ache-swap-neg.ache" > "$T/ache-swap-neg.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-swap-neg" "$T/ache-swap-neg.c"
if "$T/ache-swap-neg" > /dev/null 2>&1; then echo "FAIL swap negative ran"; exit 1; fi
emit_diff "$T/ache-swap-neg.ache"
reject "swap immutable" 'fn main() { let xs = [1, 2] swap(xs, 0, 1) }'
check_diff "$T/ache-reject.ache"
reject "swap string" 'fn main() { let mut s = "ab" swap(s, 0, 1) }'
check_diff "$T/ache-reject.ache"
reject "swap index type" 'fn main() { let mut xs = [1] swap(xs, 0, "1") }'
check_diff "$T/ache-reject.ache"
reject "swap arity" 'fn main() { let mut xs = [1] swap(xs, 0) }'
check_diff "$T/ache-reject.ache"
reject "swap is void" 'fn main() { let mut xs = [1] print(swap(xs, 0, 0)) }'
check_diff "$T/ache-reject.ache"
reject "swap redefinition" 'fn swap(xs: int, i: int, j: int) { } fn main() { }'
check_diff "$T/ache-reject.ache"
# an out-of-bounds index assignment traps with the same detail
# as an out-of-bounds read (and remove_at/insert/swap): the
# index and the length, not a bare "index out of bounds".
printf 'fn main() { let mut xs = [1, 2] xs[5] = 9 }\n' > "$T/ache-indexwrite-oob.ache"
"$SEED" emit-c "$T/ache-indexwrite-oob.ache" > "$T/ache-indexwrite-oob.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-indexwrite-oob" "$T/ache-indexwrite-oob.c"
rc=0; "$T/ache-indexwrite-oob" > "$T/ache-indexwrite-oob.out" 2> "$T/ache-indexwrite-oob.err" || rc=$?
[ $rc -eq 1 ] && [ ! -s "$T/ache-indexwrite-oob.out" ] && [ "$(cat "$T/ache-indexwrite-oob.err")" = "index out of bounds: 5 (len 2)" ] || { echo "FAIL index write oob rc=$rc"; cat "$T/ache-indexwrite-oob.out" "$T/ache-indexwrite-oob.err"; exit 1; }
emit_diff "$T/ache-indexwrite-oob.ache"
printf 'fn main() { let mut ws = ["a"] ws[0 - 1] = "b" }\n' > "$T/ache-indexwrite-neg.ache"
"$SEED" emit-c "$T/ache-indexwrite-neg.ache" > "$T/ache-indexwrite-neg.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-indexwrite-neg" "$T/ache-indexwrite-neg.c"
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
$TO "$SEED" emit-c "$T/ache-manyfns.ache" > /dev/null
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
$TO "$SEED" emit-c "$T/ache-manyglobals.ache" > /dev/null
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
$TO "$SEED" emit-c "$T/ache-manylocals.ache" > /dev/null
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
infer_cache_leg 0.5 "seed emit-c" "$T/ache-infer-cache-seed.c" "$SEED" emit-c "$T/ache-infer-cache.ache"
infer_cache_leg 0.5 "ache check" "$T/ache-infer-cache-self-check.out" "$T/ache-check" "$T/ache-infer-cache.ache"
infer_cache_leg 1 "ache emit" "$T/ache-infer-cache-self.c" "$T/ache-emit" "$T/ache-infer-cache.ache"
[ "$(cat "$T/ache-infer-cache-seed-check.out")" = "ok" ] || { echo "FAIL infer cache seed check output"; exit 1; }
[ "$(cat "$T/ache-infer-cache-self-check.out")" = "ok" ] || { echo "FAIL infer cache ache check output"; exit 1; }
diff "$T/ache-infer-cache-seed.c" "$T/ache-infer-cache-self.c" || { echo "FAIL infer cache emit differs"; exit 1; }
[ "$(grep -c 'ache_print_int((int64_t)' "$T/ache-infer-cache-seed.c")" -eq 200 ] || { echo "FAIL infer cache print count"; exit 1; }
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
match_chain_leg 0.6 "seed emit-c" "$T/ache-match-chain-seed.c" "$SEED" emit-c "$T/ache-match-chain.ache"
match_chain_leg 0.8 "ache check" "$T/ache-match-chain-self-check.out" "$T/ache-check" "$T/ache-match-chain.ache"
match_chain_leg 1.5 "ache emit" "$T/ache-match-chain-self.c" "$T/ache-emit" "$T/ache-match-chain.ache"
[ "$(cat "$T/ache-match-chain-seed-check.out")" = "ok" ] || { echo "FAIL match chain seed check output"; exit 1; }
[ "$(cat "$T/ache-match-chain-self-check.out")" = "ok" ] || { echo "FAIL match chain ache check output"; exit 1; }
diff "$T/ache-match-chain-seed.c" "$T/ache-match-chain-self.c" || { echo "FAIL match chain emit differs"; exit 1; }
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
printf 'struct P { x: int }\nlet mut counter = 1\nlet p = P(7)\nlet doubled = counter + p.x\nfn bump() -> int { counter += 1 return counter }\nfn main() { print(doubled) print(bump()) let counter = 100 print(counter) if true { let p = P(9) print(p.x) } print(p.x) print(counter) }\n' > "$T/ache-globalshadow.ache"
"$SEED" emit-c "$T/ache-globalshadow.ache" > "$T/ache-globalshadow.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-globalshadow" "$T/ache-globalshadow.c"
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
printf 'fn main() { print(ends_with("hello.ache", ".ache")) print(ends_with("hello", "")) print(ends_with("hi", "hello")) print(ends_with("hello", "hello")) print(ends_with("", "")) print(ends_with("Hello", "hello")) print(replace("aaa", "aa", "b")) print(replace("abc", "", "x")) print(replace("abc", "z", "x")) print(replace("a-b-c", "-", "")) print(replace("aaa", "a", "bb")) print(len(replace("hello world", "o", "0"))) print(replace("abab", "ab", "ba")) }\n' > "$T/ache-strpred.ache"
"$SEED" emit-c "$T/ache-strpred.ache" > "$T/ache-strpred.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-strpred" "$T/ache-strpred.c"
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
printf 'fn main() { let s = repeat("the quick brown fox. ", 5000) print(len(replace(s, "fox", "wolf"))) print(slice(replace(s, "fox", "wolf"), 10, 20)) print(len(replace(s, "the", "a"))) print(len(replace(s, "fox", ""))) print(len(replace(s, "zebra", "wolf"))) print(replace(repeat("ab", 5000), "ab", "ba") == repeat("ba", 5000)) print(replace(repeat("a", 10000), "aa", "b") == repeat("b", 5000)) print(len(replace(s, "the", repeat("x", 100)))) }\n' > "$T/ache-replace-big.ache"
"$SEED" emit-c "$T/ache-replace-big.ache" > "$T/ache-replace-big.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-replace-big" "$T/ache-replace-big.c"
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
printf 'fn main() { print(len(split("", ","))) print(join(split("a,,b", ","), "|")) print(len(split("a,,b", ","))) print(join(split(",a,", ","), "|")) print(len(split(",a,", ","))) print(join(split("abc", ""), "|")) print(len(split("abc", ""))) print(join(split("abc", "abcd"), "|")) print(join(split("aaa", "aa"), "|")) print(len(split("aaa", "aa"))) print(join(split("aaaa", "aa"), "|")) print(len(split("aaaa", "aa"))) print(join(split(",", ","), "|")) print(len(split(",", ","))) print(join(split("aXXbXXc", "XX"), "|")) }\n' > "$T/ache-splitedges.ache"
"$SEED" emit-c "$T/ache-splitedges.ache" > "$T/ache-splitedges.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-splitedges" "$T/ache-splitedges.c"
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
printf 'fn main() { print(starts_with("hello", "")) print(starts_with("", "")) print(starts_with("", "a")) print(starts_with("hi", "hello")) print(starts_with("hello", "hello")) print(starts_with("Hello", "hello")) print(starts_with("hello", "helloo")) print(starts_with("hello.ache", "hello")) }\n' > "$T/ache-startswith.ache"
"$SEED" emit-c "$T/ache-startswith.ache" > "$T/ache-startswith.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-startswith" "$T/ache-startswith.c"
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
printf 'fn main() { print(strip_prefix("hello.ache", "hello.")) print(strip_prefix("hello", "x")) print(strip_prefix("hi", "hello")) print(strip_prefix("hello", "")) print(len(strip_prefix("hello", "hello"))) print(strip_prefix("aaa", "a")) print(strip_prefix("Hello", "hello")) print(len(strip_prefix("", ""))) print(strip_suffix("hello.ache", ".ache")) print(strip_suffix("hello", "x")) print(strip_suffix("hi", "hello")) print(strip_suffix("hello", "")) print(len(strip_suffix("hello", "hello"))) print(strip_suffix("aaa", "a")) print(strip_suffix("file.tar.gz", ".gz")) print(strip_prefix(strip_suffix("src/main.ache", ".ache"), "src/")) }\n' > "$T/ache-strip.ache"
"$SEED" emit-c "$T/ache-strip.ache" > "$T/ache-strip.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-strip" "$T/ache-strip.c"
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
printf 'fn main() { print(index_of("hello world", "world")) print(index_of("hello", "z")) print(index_of("hello", "")) print(index_of("", "")) print(index_of("", "a")) print(index_of("aaa", "aa")) print(index_of("abcabc", "bc")) print(index_of("hello", "hello!")) print(slice("hello world", index_of("hello world", "world"), 11)) }\n' > "$T/ache-indexof.ache"
"$SEED" emit-c "$T/ache-indexof.ache" > "$T/ache-indexof.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-indexof" "$T/ache-indexof.c"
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
printf 'fn main() { print(last_index_of("hello world hello", "hello")) print(last_index_of("hello", "z")) print(last_index_of("hello", "")) print(last_index_of("", "")) print(last_index_of("", "a")) print(last_index_of("aaa", "aa")) print(last_index_of("abcabc", "bc")) print(last_index_of("hello", "hello!")) print(last_index_of("/a/b/c", "/")) print(slice("/a/b/c", last_index_of("/a/b/c", "/") + 1, 6)) }\n' > "$T/ache-lastindexof.ache"
"$SEED" emit-c "$T/ache-lastindexof.ache" > "$T/ache-lastindexof.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-lastindexof" "$T/ache-lastindexof.c"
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
printf 'fn main() { print(index_of_from("abcabc", "bc", 0)) print(index_of_from("abcabc", "bc", 2)) print(index_of_from("abcabc", "bc", 5)) print(index_of_from("hello", "", 3)) print(index_of_from("hello", "", 5)) print(index_of_from("hello", "o", 5)) print(index_of_from("", "", 0)) print(index_of_from("aaa", "aa", 1)) print(index_of_from("aaa", "aa", 2)) }\n' > "$T/ache-indexfrom.ache"
"$SEED" emit-c "$T/ache-indexfrom.ache" > "$T/ache-indexfrom.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-indexfrom" "$T/ache-indexfrom.c"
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
"$SEED" emit-c "$T/ache-indexfrom-oob.ache" > "$T/ache-indexfrom-oob.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-indexfrom-oob" "$T/ache-indexfrom-oob.c"
if "$T/ache-indexfrom-oob" > /dev/null 2> "$T/ache-indexfrom-oob.err"; then echo "FAIL index_of_from past end ran"; exit 1; fi
grep -q "index_of_from out of bounds" "$T/ache-indexfrom-oob.err" || { echo "FAIL index_of_from past end message"; exit 1; }
emit_diff "$T/ache-indexfrom-oob.ache"
printf 'fn main() { print(index_of_from("hello", "l", 0 - len("hello"))) }\n' > "$T/ache-indexfrom-neg.ache"
"$SEED" emit-c "$T/ache-indexfrom-neg.ache" > "$T/ache-indexfrom-neg.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-indexfrom-neg" "$T/ache-indexfrom-neg.c"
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
printf 'fn main() { let s = repeat("a", 4000000) print(last_index_of(s, repeat("a", 2000000) + "b")) print(last_index_of(s, repeat("a", 2000000))) }\n' > "$T/ache-lio-big.ache"
"$SEED" emit-c "$T/ache-lio-big.ache" > "$T/ache-lio-big.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-lio-big" "$T/ache-lio-big.c"
out=$($TO "$T/ache-lio-big") || { echo "FAIL last_index_of repetitive (rc=$?)"; exit 1; }
[ "$out" = "-1
2000000" ] || { echo "FAIL last_index_of repetitive"; exit 1; }
# the memchr skip between partial matches: a first byte that never
# occurs, one that stops occurring after the last hit, and partial
# matches that fall back to j == 0 mid-scan
printf 'fn main() { print(last_index_of("hello world", "zebra")) print(last_index_of("abcxxxxxx", "abc")) print(last_index_of("ababa", "aba")) print(last_index_of("aaaaabaaaaa", "aaab")) print(last_index_of("xyz", "y")) }\n' > "$T/ache-lio-skip.ache"
"$SEED" emit-c "$T/ache-lio-skip.ache" > "$T/ache-lio-skip.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-lio-skip" "$T/ache-lio-skip.c"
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
printf 'fn main() { print(count("hello world hello", "hello")) print(count("aaaa", "aa")) print(count("aaa", "aa")) print(count("hello", "z")) print(count("hello", "")) print(count("", "")) print(count("", "a")) print(count("abcabcabc", "abc")) print(count("a,b,c", ",")) }\n' > "$T/ache-count.ache"
"$SEED" emit-c "$T/ache-count.ache" > "$T/ache-count.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-count" "$T/ache-count.c"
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
printf 'fn main() { print(is_digit(48)) print(is_digit(57)) print(is_digit(47)) print(is_digit(58)) print(is_alpha(65)) print(is_alpha(90)) print(is_alpha(97)) print(is_alpha(122)) print(is_alpha(95)) print(is_alpha(91)) print(is_space(32)) print(is_space(9)) print(is_space(10)) print(is_space(13)) print(is_space(11)) print(is_space(12)) print(is_digit(-1)) print(is_alpha(200)) print(is_space(0)) }\n' > "$T/ache-pred.ache"
"$SEED" emit-c "$T/ache-pred.ache" > "$T/ache-pred.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-pred" "$T/ache-pred.c"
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
printf 'fn main() { print(is_upper(65)) print(is_upper(90)) print(is_upper(64)) print(is_upper(91)) print(is_upper(97)) print(is_lower(97)) print(is_lower(122)) print(is_lower(96)) print(is_lower(123)) print(is_lower(65)) print(is_hex_digit(48)) print(is_hex_digit(57)) print(is_hex_digit(65)) print(is_hex_digit(70)) print(is_hex_digit(71)) print(is_hex_digit(97)) print(is_hex_digit(102)) print(is_hex_digit(103)) print(is_hex_digit(47)) print(is_upper(-1)) print(is_lower(200)) print(is_hex_digit(0)) let mut u = 0 let mut l = 0 let mut h = 0 let mut bad = 0 let mut c = 0 while c < 128 { if is_upper(c) { u += 1 } if is_lower(c) { l += 1 } if is_hex_digit(c) { h += 1 } if is_alpha(c) != (is_upper(c) || is_lower(c)) { bad += 1 } c += 1 } print(u) print(l) print(h) print(bad) }\n' > "$T/ache-pred2.ache"
"$SEED" emit-c "$T/ache-pred2.ache" > "$T/ache-pred2.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-pred2" "$T/ache-pred2.c"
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
printf 'fn main() { let nan = 0.0 / 0.0 let inf = parse_float("inf") print(is_nan(nan)) print(is_nan(1.5)) print(is_nan(inf)) print(is_inf(inf)) print(is_inf(-inf)) print(is_inf(parse_float("1.7976931348623157e308"))) print(is_inf(0.0)) print(is_finite(1.5)) print(is_finite(-0.0)) print(is_finite(inf)) print(is_finite(nan)) print(is_finite(parse_float("5e-324"))) }\n' > "$T/ache-floatclass.ache"
"$SEED" emit-c "$T/ache-floatclass.ache" > "$T/ache-floatclass.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-floatclass" "$T/ache-floatclass.c"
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
printf 'fn main() { print(floor(1.5)) print(floor(-1.5)) print(ceil(1.5)) print(ceil(-1.5)) print(floor(-0.5)) print(ceil(-0.5)) print(floor(0.5)) print(ceil(0.5)) print(floor(-0.0)) print(ceil(-0.0)) print(floor(2.0)) print(ceil(-2.0)) print(floor(4503599627370495.5)) print(ceil(-4503599627370495.5)) print(floor(parse_float("1e308"))) print(is_nan(floor(0.0 / 0.0))) print(is_inf(ceil(parse_float("inf")))) print(floor(parse_float("5e-324"))) print(ceil(parse_float("-5e-324"))) }\n' > "$T/ache-floorceil.ache"
"$SEED" emit-c "$T/ache-floorceil.ache" > "$T/ache-floorceil.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-floorceil" "$T/ache-floorceil.c"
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
printf 'fn half(x: float) -> int { return to_int(x / 2.0) }\nfn bump(x: int) -> float { return to_float(x) + 0.5 }\nfn main() { print(to_int(1.9)) print(to_int(-1.9)) print(to_int(1.5)) print(to_int(-0.9)) print(to_int(0.0)) print(to_int(-0.0)) print(to_int(floor(-1.5))) print(to_int(ceil(-1.5))) print(to_float(3)) print(to_float(-7)) print(to_float(0)) print(to_int(to_float(42))) print(to_float(to_int(2.75))) print(half(7.0)) print(bump(1)) print(to_int(4503599627370495.5)) print(to_int(-9223372036854775808.0)) print(to_float(9007199254740993)) print(to_int(to_float(9007199254740992))) }\n' > "$T/ache-tointfloat.ache"
"$SEED" emit-c "$T/ache-tointfloat.ache" > "$T/ache-tointfloat.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-tointfloat" "$T/ache-tointfloat.c"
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
    "$SEED" emit-c "$T/ache-toint-bad.ache" > "$T/ache-toint-bad.c"
    cc -O2 -Wall -Wextra -Werror -o "$T/ache-toint-bad" "$T/ache-toint-bad.c"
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
reject "let shadows to_int" 'fn main() { let to_int = 1 print(to_int) }'
check_diff "$T/ache-reject.ache"
# sqrt is correctly rounded without libm (integer root of the
# scaled mantissa): exact on perfect squares, -0 stays -0, a
# negative input is nan, inf and subnormal inputs round right
printf 'fn main() { print(sqrt(2.0)) print(sqrt(4.0)) print(sqrt(0.25)) print(sqrt(0.0)) print(sqrt(-0.0)) print(is_nan(sqrt(-1.0))) print(sqrt(parse_float("inf"))) print(sqrt(1e308)) print(sqrt(parse_float("5e-324"))) print(sqrt(152399025.0)) }\n' > "$T/ache-sqrt.ache"
"$SEED" emit-c "$T/ache-sqrt.ache" > "$T/ache-sqrt.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-sqrt" "$T/ache-sqrt.c"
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
printf 'fn main() { print(str_float(sqrt(2.0))) print(str_float(sqrt(3.0))) print(str_float(sqrt(5.0))) print(str_float(sqrt(10.0))) print(str_float(sqrt(0.1))) print(str_float(sqrt(1e300))) print(str_float(sqrt(1e-300))) print(str_float(sqrt(parse_float(\"1.7976931348623157e308\")))) print(str_float(sqrt(parse_float(\"2.2250738585072014e-308\")))) print(str_float(sqrt(parse_float(\"5e-324\") * 3.0))) print(str_float(sqrt(parse_float(\"5e-324\") * 1000000.0))) print(str_float(sqrt(4503599627370496.0))) print(str_float(sqrt(9007199254740992.0))) print(str_float(sqrt(123456789.0 * 123456789.0))) let mut total = 0.0 for i in 1..100000 { total = total + sqrt(i * 0.37) } print(str_float(total)) let mut total2 = 0.0 let mut v = 1.0 for i in 0..600 { total2 = total2 + sqrt(v) v = v * 1.5 } print(str_float(total2)) let mut total3 = 0.0 let mut w = 1.0 for i in 0..600 { total3 = total3 + sqrt(w) w = w / 1.5 } print(str_float(total3)) }\n' > "$T/ache-sqrt-exact.ache"
"$SEED" emit-c "$T/ache-sqrt-exact.ache" > "$T/ache-sqrt-exact.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-sqrt-exact" "$T/ache-sqrt-exact.c"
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
printf 'fn main() { let a = "hello" let b = "hi" let mut i = 0 let mut sum = 0 while i < 1000 { sum += len(a) + len(b) + byte_at(a, 4) + byte_at(b, 1) i += 1 } print(sum) print(slice(a, 1, 3)) print(slice(b, 0, 2)) print(len("")) print(len(a + b)) }\n' > "$T/ache-strlencache.ache"
"$SEED" emit-c "$T/ache-strlencache.ache" > "$T/ache-strlencache.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-strlencache" "$T/ache-strlencache.c"
out=$("$T/ache-strlencache") || { echo "FAIL string length cache (rc=$?)"; exit 1; }
[ "$out" = "223000
el
hi
0
7" ] || { echo "FAIL string length cache"; "$T/ache-strlencache"; exit 1; }
check_diff "$T/ache-strlencache.ache"
emit_diff "$T/ache-strlencache.ache"
printf 'fn main() { let a = "hello" print(len(a)) print(byte_at(a, 5)) }\n' > "$T/ache-byteoob.ache"
"$SEED" emit-c "$T/ache-byteoob.ache" > "$T/ache-byteoob.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-byteoob" "$T/ache-byteoob.c"
rc=0; "$T/ache-byteoob" > /dev/null 2>&1 || rc=$?
[ $rc -eq 1 ] || { echo "FAIL byte_at bounds after cache rc=$rc"; exit 1; }
# upper/lower fold ASCII only; digits, punctuation and non-ASCII
# bytes pass through, the input string is not mutated
printf 'fn main() { let s = "Hello, World! 123" print(upper(s)) print(lower(s)) print(s) print(upper("")) print(lower("ABC xyz")) print(upper("a-z A-Z")) }\n' > "$T/ache-case.ache"
"$SEED" emit-c "$T/ache-case.ache" > "$T/ache-case.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-case" "$T/ache-case.c"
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
printf 'fn main() { print(repeat("ab", 3)) print(repeat("x", 1)) print(len(repeat("ab", 0))) print(len(repeat("ab", -2))) print(len(repeat("", 5))) print(repeat("-", 5)) }\n' > "$T/ache-repeat.ache"
"$SEED" emit-c "$T/ache-repeat.ache" > "$T/ache-repeat.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-repeat" "$T/ache-repeat.c"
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
"$SEED" emit-c "$T/ache-repeat-big.ache" > "$T/ache-repeat-big.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-repeat-big" "$T/ache-repeat-big.c"
rc=0; "$T/ache-repeat-big" > /dev/null 2> "$T/ache-repeat-big.err" || rc=$?
[ $rc -eq 1 ] && grep -q "repeat: result too large" "$T/ache-repeat-big.err" || { echo "FAIL repeat overflow rc=$rc"; exit 1; }
# a count under the size cap but far beyond allocatable memory
# must trap as out of memory (the checked allocator), not write
# through a null malloc result; "result too large" is only the
# size-cap trap above, matching the native backend's two traps
printf 'fn main() { print(repeat("a", 4000000000000000000)) }\n' > "$T/ache-repeat-oom.ache"
"$SEED" emit-c "$T/ache-repeat-oom.ache" > "$T/ache-repeat-oom.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-repeat-oom" "$T/ache-repeat-oom.c"
rc=0; "$T/ache-repeat-oom" > /dev/null 2> "$T/ache-repeat-oom.err" || rc=$?
[ $rc -eq 1 ] && grep -qx "out of memory" "$T/ache-repeat-oom.err" || { echo "FAIL repeat oom rc=$rc"; exit 1; }
reject "repeat arity" 'fn main() { print(repeat("a")) }'
check_diff "$T/ache-reject.ache"
reject "repeat string count" 'fn main() { print(repeat("a", "b")) }'
check_diff "$T/ache-reject.ache"
reject "repeat redefinition" 'fn repeat(s: string, n: int) -> string { return s } fn main() { }'
check_diff "$T/ache-reject.ache"
# trim_chars: byte cutset from both ends; empty cutset is the
# identity, an all-cutset string trims to ""
printf 'fn main() { print(trim_chars("xxhelloxy", "xy")) print(trim_chars("  hi  ", "")) print(len(trim_chars("aaa", "a"))) print(trim_chars("abca", "ac")) print(trim_chars("", "x")) }\n' > "$T/ache-trimchars.ache"
"$SEED" emit-c "$T/ache-trimchars.ache" > "$T/ache-trimchars.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-trimchars" "$T/ache-trimchars.c"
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
printf 'fn main() { print(len(trim_chars(repeat("a", 100000), repeat("b", 100000) + "a"))) print(len(trim_chars(repeat("ab", 50000), repeat("c", 100000)))) }\n' > "$T/ache-trimchars-big.ache"
"$SEED" emit-c "$T/ache-trimchars-big.ache" > "$T/ache-trimchars-big.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-trimchars-big" "$T/ache-trimchars-big.c"
out=$($TO "$T/ache-trimchars-big") || { echo "FAIL trim_chars long cutset (rc=$?)"; exit 1; }
[ "$out" = "0
100000" ] || { echo "FAIL trim_chars long cutset"; exit 1; }
emit_diff "$T/ache-trimchars-big.ache"
# alternating len/byte_at/ends_with over two long strings must
# stay linear: the length cache has 64 slots, so neither string
# evicts the other (one entry made this quadratic)
printf 'fn main() { let a = repeat("a", 200000) let b = repeat("b", 200000) let mut sum = 0 let mut i = 0 while i < 200000 { sum += byte_at(a, i) + byte_at(b, i) + len(a) + len(b) if ends_with(a, "a") { sum += 1 } i += 1 } print(sum) }\n' > "$T/ache-lencache.ache"
"$SEED" emit-c "$T/ache-lencache.ache" > "$T/ache-lencache.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-lencache" "$T/ache-lencache.c"
out=$($TO "$T/ache-lencache") || { echo "FAIL length cache alternation (rc=$?)"; exit 1; }
[ "$out" = "80039200000" ] || { echo "FAIL length cache alternation"; exit 1; }
emit_diff "$T/ache-lencache.ache"
# pad_left/pad_right: byte width, pad string cycles and truncates;
# already-wide and negative widths pass through, an empty pad traps
# only when padding is needed, huge widths trap instead of wrapping
printf 'fn main() { print(pad_left("42", 5, "0")) print(pad_right("ab", 5, "xy")) print(pad_left("hello", 3, "0")) print(pad_right("hi", -1, "x")) print(pad_left("hi", 2, "")) print(pad_left("", 3, "ab")) }\n' > "$T/ache-pad.ache"
"$SEED" emit-c "$T/ache-pad.ache" > "$T/ache-pad.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-pad" "$T/ache-pad.c"
out=$("$T/ache-pad") || { echo "FAIL pad (rc=$?)"; exit 1; }
[ "$out" = "00042
abxyx
hello
hi
hi
aba" ] || { echo "FAIL pad"; exit 1; }
check_diff "$T/ache-pad.ache"
emit_diff "$T/ache-pad.ache"
printf 'fn main() { print(pad_left("a", 5, "")) }\n' > "$T/ache-pad-empty.ache"
"$SEED" emit-c "$T/ache-pad-empty.ache" > "$T/ache-pad-empty.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-pad-empty" "$T/ache-pad-empty.c"
rc=0; "$T/ache-pad-empty" > /dev/null 2> "$T/ache-pad-empty.err" || rc=$?
[ $rc -eq 1 ] && grep -q "pad_left: empty pad" "$T/ache-pad-empty.err" || { echo "FAIL pad empty rc=$rc"; exit 1; }
printf 'fn main() { print(pad_right("a", 9223372036854775807, "x")) }\n' > "$T/ache-pad-big.ache"
"$SEED" emit-c "$T/ache-pad-big.ache" > "$T/ache-pad-big.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-pad-big" "$T/ache-pad-big.c"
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
printf 'fn main() { print(len(repeat("x", 100000))) print(byte_at(repeat("x", 100000), 99999)) print(len(repeat("abc", 100000))) print(slice(repeat("abc", 100000), 299991, 300000)) print(slice(repeat("abcdefghij", 10000), 99990, 100000)) print(repeat("ab", 16)) print(repeat("ab", 17)) print(slice(pad_left("x", 100001, "=-"), 99996, 100001)) print(slice(pad_right("ab", 100000, "xyz"), 99997, 100000)) print(pad_left("x", 33, "=-")) print(len(pad_right("", 99999, "abcdefg"))) print(slice(pad_right("", 99999, "abcdefg"), 99993, 99999)) }\n' > "$T/ache-fill.ache"
"$SEED" emit-c "$T/ache-fill.ache" > "$T/ache-fill.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-fill" "$T/ache-fill.c"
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
printf 'fn main() { print(0_010) print(0_08) print(0_) print(000_) print(00_010) print(0__010) print(010) print(-0_010) print(0_0) print(0_010.5) print(0_.5) print(0_0e1_0) print(0x_010) print(-0_9223372036854775808) print(match 10 { 0_010 => 1, _ => 2 }) print(match 8 { 010 => 1, 0_08 => 2, _ => 3 }) }\n' > "$T/ache-zerolit.ache"
"$SEED" emit-c "$T/ache-zerolit.ache" > "$T/ache-zerolit.c" 2> "$T/ache-zerolit.err"
[ ! -s "$T/ache-zerolit.err" ] || { echo "FAIL zerolit emit stderr"; cat "$T/ache-zerolit.err"; exit 1; }
cc -O2 -Wall -Wextra -Werror -o "$T/ache-zerolit" "$T/ache-zerolit.c"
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
printf 'fn main() { print(0xFF) print(0X10) print(0xdead_beef) print(0x0) print(-0xA) print(0x7FFFFFFFFFFFFFFF) print(0xCC & 0x0F) let x = 0x2A print(match x { 0x2a => 1, _ => 0 }) }\n' > "$T/ache-hex.ache"
"$SEED" emit-c "$T/ache-hex.ache" > "$T/ache-hex.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-hex" "$T/ache-hex.c"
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
{ printf 'fn main() { print(17976931348623157'; head -c 292 /dev/zero | tr '\0' 0; printf '.0) print(0.'; head -c 323 /dev/zero | tr '\0' 0; printf '5) }\n'; } > "$T/ache-floatbound.ache"
"$SEED" emit-c "$T/ache-floatbound.ache" > "$T/ache-floatbound.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-floatbound" "$T/ache-floatbound.c"
out=$("$T/ache-floatbound") || { echo "FAIL float boundary literals (rc=$?)"; exit 1; }
[ "$out" = "1.7976931348623157e+308
5e-324" ] || { echo "FAIL float boundary literals"; exit 1; }
check_diff "$T/ache-floatbound.ache"
emit_diff "$T/ache-floatbound.ache"
# exponent float literals: 1e3, 1.5e-3, 2E+2; a zero mantissa
# stays zero however large the exponent digits, and range checks
# apply to exponent form exactly as to plain form
printf 'fn main() { print(1e3) print(1.5e-3) print(2E+2) print(0e-999) print(0.0e999) print(str_float(1.7976931348623157e308)) print(str_float(5e-324)) print(1_0e1_0) }\n' > "$T/ache-floatexp.ache"
"$SEED" emit-c "$T/ache-floatexp.ache" > "$T/ache-floatexp.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-floatexp" "$T/ache-floatexp.c"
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
"$SEED" emit-c "$T/ache-exparm.ache" > "$T/ache-exparm.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-exparm" "$T/ache-exparm.c"
out=$("$T/ache-exparm") || { echo "FAIL exponent match arm (rc=$?)"; exit 1; }
[ "$out" = "2" ] || { echo "FAIL exponent match arm"; exit 1; }
check_diff "$T/ache-exparm.ache"
emit_diff "$T/ache-exparm.ache"
check_diff "$T/ache-reject.ache"
reject "hex duplicate arm" 'fn main() { let x = 16 print(match x { 0x10 => 1, 16 => 2, _ => 3 }) }'
check_diff "$T/ache-reject.ache"
reject "hex negative zero arm" 'fn main() { let x = 0 print(match x { -0x0 => 1, 0 => 2, _ => 3 }) }'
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
    full_cmd emit-c examples/fib.ache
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
printf 'fn main() { print("hello") eprint("oops") }\n' > "$T/ache-wfull.ache"
"$SEED" emit-c "$T/ache-wfull.ache" > "$T/ache-wfull.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-wfull" "$T/ache-wfull.c"
emit_diff "$T/ache-wfull.ache"
printf 'fn main() { print("x") return print("y") }\n' > "$T/ache-wfull2.ache"
"$SEED" emit-c "$T/ache-wfull2.ache" > "$T/ache-wfull2.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-wfull2" "$T/ache-wfull2.c"
printf 'fn main() { print("x") exit(0) }\n' > "$T/ache-wfull3.ache"
"$SEED" emit-c "$T/ache-wfull3.ache" > "$T/ache-wfull3.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-wfull3" "$T/ache-wfull3.c"
printf 'fn main() { print("x") exit(3) }\n' > "$T/ache-wfull4.ache"
"$SEED" emit-c "$T/ache-wfull4.ache" > "$T/ache-wfull4.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-wfull4" "$T/ache-wfull4.c"
# a valued return from main, and any exit code the OS reports
# as 0 (256), take the same delivery check as exit(0)
printf 'fn main() -> int { print("x") return 0 }\n' > "$T/ache-wfull5.ache"
"$SEED" emit-c "$T/ache-wfull5.ache" > "$T/ache-wfull5.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-wfull5" "$T/ache-wfull5.c"
emit_diff "$T/ache-wfull5.ache"
printf 'fn main() { print("x") exit(256) }\n' > "$T/ache-wfull6.ache"
"$SEED" emit-c "$T/ache-wfull6.ache" > "$T/ache-wfull6.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-wfull6" "$T/ache-wfull6.c"
emit_diff "$T/ache-wfull6.ache"
printf 'fn main() -> int { print("x") return 256 }\n' > "$T/ache-wfull7.ache"
"$SEED" emit-c "$T/ache-wfull7.ache" > "$T/ache-wfull7.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-wfull7" "$T/ache-wfull7.c"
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
rc=0; "$SEED" emit-c compiler/emit.ache 2> "$T/ache-pipe.err" | head -c 10 > /dev/null || rc=$?
[ $rc -eq 2 ] && grep -q "stdout: write failed" "$T/ache-pipe.err" || { echo "FAIL seed closed pipe rc=$rc"; exit 1; }
printf 'fn main() { for i in 0..20000 { print("0123456789") } }\n' > "$T/ache-spam.ache"
"$SEED" emit-c "$T/ache-spam.ache" > "$T/ache-spam.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-spam" "$T/ache-spam.c"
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
rc=0; ( ulimit -f 1; "$SEED" emit-c compiler/emit.ache > "$T/ache-xfsz.out" 2> "$T/ache-pipe.err" ) || rc=$?
[ $rc -eq 2 ] && grep -q "stdout: write failed" "$T/ache-pipe.err" || { echo "FAIL seed file-size limit rc=$rc"; exit 1; }
rc=0; ( ulimit -f 1; "$T/ache-spam" > "$T/ache-xfsz.out" 2> "$T/ache-pipe.err" ) || rc=$?
[ $rc -eq 2 ] && grep -q "stdout: write failed" "$T/ache-pipe.err" || { echo "FAIL generated file-size limit rc=$rc"; exit 1; }
rc=0; ( ulimit -f 1; "$SEED" lex "$T/ache-biglex.ache" > "$T/ache-xfsz.out" 2> "$T/ache-pipe.err" ) || rc=$?
[ $rc -eq 2 ] && grep -q "stdout: write failed" "$T/ache-pipe.err" || { echo "FAIL ache lex file-size limit rc=$rc"; exit 1; }
# a raw CR byte inside a string is legal and keeps its value;
# codegen escapes it so the C literal stays valid under -Werror
printf 'fn main() { print(len("a\rb")) print("a\rb" == "a\\rb") print(match "x\ry" { "x\\ry" => 7, _ => 0 }) }\n' > "$T/ache-rawcr.ache"
"$SEED" emit-c "$T/ache-rawcr.ache" > "$T/ache-rawcr.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-rawcr" "$T/ache-rawcr.c"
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
printf 'fn main() { print(len("??/n")) print("??/n") print(len("a??/")) print("a??/") print("???/") print(len("????/")) print("??=??(??)??!??<??>??-??\047") print(match "??/" { "??/" => 1, _ => 0 }) }\n' > "$T/ache-trigraph.ache"
"$SEED" lex "$T/ache-trigraph.ache" > "$T/ache-seed.tokens" 2> "$T/ache-seed.err"
[ ! -s "$T/ache-seed.err" ] || { echo "FAIL trigraph lex stderr not empty"; exit 1; }
grep -qF '"??/n"' "$T/ache-seed.tokens" || { echo "FAIL trigraph token text"; exit 1; }
"$T/ache-lex" "$T/ache-trigraph.ache" > "$T/ache-self.tokens" 2> "$T/ache-self.err"
diff "$T/ache-seed.tokens" "$T/ache-self.tokens"
diff "$T/ache-seed.err" "$T/ache-self.err"
"$SEED" emit-c "$T/ache-trigraph.ache" > "$T/ache-trigraph.c" 2> "$T/ache-seed.err"
[ ! -s "$T/ache-seed.err" ] || { echo "FAIL trigraph emit stderr not empty"; exit 1; }
grep -qF '?\?/n' "$T/ache-trigraph.c" || { echo "FAIL trigraph not escaped in C"; exit 1; }
printf '4\n??/n\n4\na??/\n???/\n5\n??=??(??)??!??<??>??-??\047\n1\n' > "$T/ache-trigraph.expected"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-trigraph" "$T/ache-trigraph.c"
rc=0; "$T/ache-trigraph" > "$T/ache-trigraph.out" 2> "$T/ache-trigraph.err" || rc=$?
[ $rc -eq 0 ] && [ ! -s "$T/ache-trigraph.err" ] || { echo "FAIL trigraph program rc=$rc"; cat "$T/ache-trigraph.err"; exit 1; }
cmp "$T/ache-trigraph.expected" "$T/ache-trigraph.out" || { echo "FAIL trigraph string bytes"; od -An -c "$T/ache-trigraph.out"; exit 1; }
# and with trigraph conversion actually enabled, not just warned about
cc -O2 -Wall -Wextra -Werror -trigraphs -o "$T/ache-trigraph-tri" "$T/ache-trigraph.c"
rc=0; "$T/ache-trigraph-tri" > "$T/ache-trigraph.out" 2> "$T/ache-trigraph.err" || rc=$?
[ $rc -eq 0 ] && [ ! -s "$T/ache-trigraph.err" ] || { echo "FAIL trigraph program (-trigraphs) rc=$rc"; cat "$T/ache-trigraph.err"; exit 1; }
cmp "$T/ache-trigraph.expected" "$T/ache-trigraph.out" || { echo "FAIL trigraph string bytes (-trigraphs)"; od -An -c "$T/ache-trigraph.out"; exit 1; }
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
"$SEED" emit-c "$T/ache-longcr.ache" > "$T/ache-longcr.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-longcr" "$T/ache-longcr.c"
out=$("$T/ache-longcr") || { echo "FAIL long raw CR literal (rc=$?)"; exit 1; }
[ "$out" = "100001" ] || { echo "FAIL long raw CR literal"; exit 1; }
emit_diff "$T/ache-longcr.ache"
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
"$SEED" emit-c "$T/ache-nodupstr.ache" > "$T/ache-nodupstr.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-nodupstr" "$T/ache-nodupstr.c"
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
printf 'fn main() { let a = [1, 2] let mut b = copy(a) push(b, 3) b[0] = 9 print(len(a)) print(a[0]) print(len(b)) print(b[0]) let mut m = map_new() map_set(m, "k", 1) let mut n = copy(m) map_set(n, "k", 7) map_set(n, "j", 8) print(map_len(m)) print(map_get(m, "k")) print(map_len(n)) print(map_get(n, "k")) let s = "hi" let mut t = copy(s) t += "!" print(s) print(t) let mut xs = [3, 1, 2] let mut ys = xs push(ys, 4) print(len(xs)) let zs = xs sort(xs) print(zs[0]) print(len(zs)) let mut w = match 1 { 1 => copy(a), _ => [9] } push(w, 5) print(len(a)) print(len(w)) }\n' > "$T/ache-copy-builtin.ache"
"$SEED" emit-c "$T/ache-copy-builtin.ache" > "$T/ache-copy-builtin.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-copy-builtin" "$T/ache-copy-builtin.c"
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
printf 'fn main() { let xs = [10, 20, 30, 40] let mid = slice(xs, 1, 3) print(len(mid)) print(mid[0]) print(mid[1]) print(len(slice(xs, 0, 0))) print(len(slice(xs, 4, 4))) print(len(slice(xs, 0, 4))) let mut tail = slice(xs, 2, 4) push(tail, 50) tail[0] = 99 print(len(xs)) print(xs[2]) print(len(tail)) print(tail[0]) let words = ["ache", "blood", "ache"] print(join(slice(words, 1, 3), "-")) print(join(slice(words, 0, 1), "-")) print(len(slice(words, 3, 3))) let rev = [40, 10, 30] let mut sorted = slice(rev, 0, 3) sort(sorted) print(sorted[0]) print(rev[0]) print(slice("abcdef", 1, 4)) print(slice("abc", 3, 3) == "") }\n' > "$T/ache-slicearray.ache"
"$SEED" emit-c "$T/ache-slicearray.ache" > "$T/ache-slicearray.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-slicearray" "$T/ache-slicearray.c"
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
# out-of-range array bounds trap at runtime with string slice's
# message, constant bounds included
for bad_slice in 'slice([1, 2], 0, 5)' 'slice([1, 2], -1, 1)' 'slice([1, 2], 2, 1)' 'slice(["a"], 0, 2)' 'slice("ab", 0, 5)'; do
    printf 'fn main() { print(len(%s)) }\n' "$bad_slice" > "$T/ache-slice-bad.ache"
    "$SEED" emit-c "$T/ache-slice-bad.ache" > "$T/ache-slice-bad.c"
    cc -O2 -Wall -Wextra -Werror -o "$T/ache-slice-bad" "$T/ache-slice-bad.c"
    rc=0; err=$("$T/ache-slice-bad" 2>&1 >/dev/null) || rc=$?
    [ $rc -eq 1 ] && [ "$err" = "slice out of bounds" ] || { echo "FAIL $bad_slice rc=$rc err=$err"; exit 1; }
done
reject "slice int arg" 'fn main() { print(slice(1, 0, 1)) }'
check_diff "$T/ache-reject.ache"
reject "slice map arg" 'fn main() { let m = map_new() print(slice(m, 0, 1)) }'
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
printf 'fn main() { print(env_get("ACHE_TEST_NEW")) print(env_set("ACHE_TEST_NEW", "one")) print(env_get("ACHE_TEST_NEW")) let before = env_get("ACHE_TEST_NEW") print(env_set("ACHE_TEST_NEW", "second")) print(before) print(len(before)) print(env_get("ACHE_TEST_NEW")) print(env_set("ACHE_TEST_NEW", "")) print(env_has("ACHE_TEST_NEW")) print(len(env_get("ACHE_TEST_NEW"))) print(env_set("", "x")) print(env_set("A=B", "x")) print(env_unset("ACHE_TEST_NEW")) print(env_has("ACHE_TEST_NEW")) print(env_unset("ACHE_TEST_NEW")) print(env_unset("")) print(env_unset("A=B")) }\n' > $T/ache-envset.ache
"$SEED" emit-c $T/ache-envset.ache > $T/ache-envset.c
cc -O2 -Wall -Wextra -Werror -o $T/ache-envset $T/ache-envset.c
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
0" ] || { echo "FAIL env_set/env_unset"; ACHE_TEST_NEW=outer $T/ache-envset; exit 1; }
check_diff $T/ache-envset.ache
emit_diff $T/ache-envset.ache
# env_set arguments evaluate left to right like every call
printf 'let mut n = 0\nfn key() -> string { n = n + 1 return "ACHE_TEST_SEQ" }\nfn val() -> string { n = n + 10 return str(n) }\nfn main() { print(env_set(key(), val())) print(env_get("ACHE_TEST_SEQ")) print(n) }\n' > $T/ache-envseq.ache
"$SEED" emit-c $T/ache-envseq.ache > $T/ache-envseq.c
cc -O2 -Wall -Wextra -Werror -o $T/ache-envseq $T/ache-envseq.c
[ "$($T/ache-envseq)" = "1
11
11" ] || { echo "FAIL env_set arg order"; $T/ache-envseq; exit 1; }
check_diff $T/ache-envseq.ache
emit_diff $T/ache-envseq.ache
reject "env_set arity" 'fn main() { print(env_set("A")) }'
check_diff $T/ache-reject.ache
reject "env_set type" 'fn main() { print(env_set("A", 1)) }'
check_diff $T/ache-reject.ache
reject "env_unset type" 'fn main() { print(env_unset(1)) }'
check_diff $T/ache-reject.ache
reject "env_set redefinition" 'fn env_set(a: string, b: string) -> bool { return true } fn main() { print(env_set("A", "B")) }'
check_diff $T/ache-reject.ache
# cwd/chdir/pid: cwd is a snapshot (ends_with, since /tmp may be a
# symlink), chdir moves relative file paths with it and is false
# -- leaving cwd unchanged -- for a missing path, "", and a file;
# pid is positive and stable within the process
rm -rf $T/ache-cwdtest && mkdir -p $T/ache-cwdtest/sub
printf "fn main() { print(pid() > 0) print(pid() == pid()) print(chdir(\"$T/ache-cwdtest\")) print(ends_with(cwd(), \"/ache-cwdtest\")) let before = cwd() print(chdir(\"sub\")) print(ends_with(cwd(), \"/ache-cwdtest/sub\")) print(ends_with(before, \"/ache-cwdtest\")) print(write_file(\"rel.txt\", \"hi\")) print(read_file(\"rel.txt\")) print(chdir(\"..\")) print(ends_with(cwd(), \"/ache-cwdtest\")) print(chdir(\"$T/ache-no-such-dir-xyz\")) print(chdir(\"\")) print(chdir(\"/etc/passwd\")) print(ends_with(cwd(), \"/ache-cwdtest\")) }\n" > $T/ache-cwd.ache
"$SEED" emit-c $T/ache-cwd.ache > $T/ache-cwd.c
cc -O2 -Wall -Wextra -Werror -o $T/ache-cwd $T/ache-cwd.c
[ "$($T/ache-cwd)" = "1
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
1" ] || { echo "FAIL cwd/chdir/pid"; $T/ache-cwd; exit 1; }
[ -f $T/ache-cwdtest/sub/rel.txt ] || { echo "FAIL chdir relative write"; exit 1; }
check_diff $T/ache-cwd.ache
emit_diff $T/ache-cwd.ache
reject "cwd arity" 'fn main() { print(cwd(1)) }'
check_diff $T/ache-reject.ache
reject "pid arity" 'fn main() { print(pid(1)) }'
check_diff $T/ache-reject.ache
reject "chdir type" 'fn main() { print(chdir(1)) }'
check_diff $T/ache-reject.ache
reject "cwd redefinition" 'fn cwd() -> string { return "" } fn main() { print(cwd()) }'
check_diff $T/ache-reject.ache
reject "pid shadow" 'fn main() { let pid = 1 print(pid) }'
check_diff $T/ache-reject.ache

# --- alloc regression block (rebased onto 1bd0201) ---
# no-op string operations share their input instead of copying
# it (strings are immutable, so sharing is unobservable), and
# chr interns one-byte strings: values must be unchanged,
# including leading-only trim, a case fold that starts late,
# identity replace and empty/full slices
printf 'fn main() { print("[" + trim("  hi") + "]") print("[" + trim("hi") + "]") print(upper("ABC")) print(lower("abc")) print(upper("123abc")) print(replace("abc", "z", "q")) print(replace("abc", "b", "b")) print(repeat("abc", 1)) print("[" + slice("abc", 0, 3) + "]") print("[" + slice("abc", 1, 1) + "]") print("abc" + "") print("" + "abc") print(chr(65) + chr(65) + chr(255) == "AA" + chr(255)) print(trim_chars("xxhi", "x")) print(trim_chars("hi", "")) }\n' > $T/ache-noopstr.ache
"$SEED" emit-c $T/ache-noopstr.ache > $T/ache-noopstr.c
cc -O2 -Wall -Wextra -Werror -o $T/ache-noopstr $T/ache-noopstr.c
[ "$($T/ache-noopstr)" = "[hi]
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
check_diff $T/ache-noopstr.ache
emit_diff $T/ache-noopstr.ache
# ...and at scale: no-op operations on a 200KB string in a loop
# must not retain a fresh copy per iteration (5000 iterations
# of five copying no-ops retained ~5GB before sharing)
printf 'fn main() { let s = repeat("ABCDEFGH", 25000) let mut t = 0 let mut i = 0 while i < 5000 { t += len(trim(s)) + len(upper(s)) + len(replace(s, "z", "q")) + len(slice(s, 0, len(s))) + len(s + "") i += 1 } print(t) }\n' > $T/ache-noopbig.ache
"$SEED" emit-c $T/ache-noopbig.ache > $T/ache-noopbig.c
cc -O2 -Wall -Wextra -Werror -o $T/ache-noopbig $T/ache-noopbig.c
[ "$($TO $T/ache-noopbig)" = "5000000000" ] || { echo "FAIL no-op string sharing scale"; exit 1; }
emit_diff $T/ache-noopbig.ache
# every two-byte operator and keyword still lexes the same in
# the self-hosted compiler (byte-matched operators, direct
# keyword comparisons instead of per-token array literals)
printf 'enum E { A, B } fn f(x: int) -> int { return x } fn main() { let mut a = 8 let mut b = 2 a += b a -= 1 a *= 2 a /= 3 a %%= 4 print(a == 2) print(a != b) print(a <= b) print(a >= b) print(a > 0 && b > 0) print(a > 9 || b > 0) print(f(a << 2)) print(a >> 1) print(match E.B { E.A => 1, E.B => 2 }) for i in 0..3 { print(i) } let mut c = 12 c &= 10 c |= 3 c ^= 5 c <<= 1 c >>= 2 print(c) let mut s = "x" s += "y" print(s) }\n' > $T/ache-ops2.ache
"$SEED" emit-c $T/ache-ops2.ache > $T/ache-ops2.c
cc -O2 -Wall -Wextra -Werror -o $T/ache-ops2 $T/ache-ops2.c
[ "$($T/ache-ops2)" = "1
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
check_diff $T/ache-ops2.ache
emit_diff $T/ache-ops2.ache

# a nested match's binder does not un-shadow an enclosing match's
# binder: here the inner arm's a is the outer binder (an int), not
# the immutable array a, so binding it mutably is fine. Tracking
# only the innermost binder name rejected this valid program.
printf 'enum E { A(int), B } fn main() { let a = [1] let mut b = match E.A(5) { E.A(a) => match E.A(6) { E.A(x) => a, _ => 9 }, _ => 8 } print(b) }\n' > "$T/ache-nested-binder.ache"
"$SEED" check "$T/ache-nested-binder.ache" > /dev/null || { echo "FAIL nested match binder rejected"; exit 1; }
"$SEED" emit-c "$T/ache-nested-binder.ache" > "$T/ache-nested-binder.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-nested-binder" "$T/ache-nested-binder.c"
out=$("$T/ache-nested-binder") || { echo "FAIL nested match binder value (rc=$?)"; exit 1; }
[ "$out" = "5" ] || { echo "FAIL nested match binder value"; exit 1; }
check_diff "$T/ache-nested-binder.ache"
emit_diff "$T/ache-nested-binder.ache"
reject "mutable alias direct" 'fn main() { let a = [1] let mut b = a push(b, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias map" 'fn main() { let m = map_new() let mut n = m map_set(n, "k", 1) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias string array" 'fn main() { let a = ["x"] let mut b = a push(b, "y") }'
check_diff "$T/ache-reject.ache"
reject "mutable alias chain" 'fn main() { let a = [1] let b = a let mut c = b push(c, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias match" 'fn main() { let a = [1] let mut b = match 1 { 1 => [9], _ => a } push(b, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias nested match" 'fn main() { let a = [1] let mut b = match 1 { 1 => match 2 { 2 => a, _ => [9] }, _ => [8] } push(b, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias assignment expr" 'fn main() { let a = [1] let mut b = [0] let mut c = (b = a) push(c, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias rebind" 'fn main() { let a = [1] let mut b = [0] b = a push(b, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias rebind match" 'fn main() { let a = [1] let mut b = [0] b = match 1 { 1 => a, _ => [9] } push(b, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias global" 'let G = [1] fn main() { let mut b = G push(b, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias global init" 'let G = [1] let mut H = G fn main() { push(H, 2) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias global rebind" 'let G = [1] let mut H = [0] fn main() { H = G push(H, 2) }'
check_diff "$T/ache-reject.ache"
reject "copy int arg" 'fn main() { print(copy(1)) }'
check_diff "$T/ache-reject.ache"
reject "copy arity" 'fn main() { let a = [1] print(copy(a, a)) }'
check_diff "$T/ache-reject.ache"
reject "copy redefinition" 'fn copy(x: int) -> int { return x } fn main() { print(1) }'
check_diff "$T/ache-reject.ache"
reject "copy shadow" 'fn main() { let copy = [1] print(len(copy)) }'
check_diff "$T/ache-reject.ache"
reject "mutable alias nested binder" 'enum E { A(int), B } fn main() { let a = [1] let mut b = match E.A(5) { E.A(x) => match E.A(6) { E.A(y) => a, _ => [9] }, _ => [8] } push(b, 2) }'
check_diff "$T/ache-reject.ache"
reject "copy float arg" 'fn main() { print(copy(1.5)) }'
check_diff "$T/ache-reject.ache"
reject "copy bool arg" 'fn main() { print(copy(true)) }'
check_diff "$T/ache-reject.ache"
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
"$SEED" emit-c compiler/elf.ache > "$T/ache-elf.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-elf" "$T/ache-elf.c"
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
"$SEED" emit-c "$T/ache-elf-dup.ache" > "$T/ache-elf-dup.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-elf-dup" "$T/ache-elf-dup.c"
rm -f "$T/ache-dup-out"
expect_fail 1 "duplicate label accepted" "$T/ache-elf-dup" "$T/ache-dup-out" 2>/dev/null
[ ! -e "$T/ache-dup-out" ] || { echo "FAIL duplicate label wrote output"; exit 1; }
out=$(wc -c < "$T/ache-hello") || { echo "FAIL elf size (rc=$?)"; exit 1; }
[ "$out" -eq 20488 ] || { echo "FAIL elf size"; exit 1; }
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
        "$SEED" emit-c "$T/ache-elf-$name.ache" > "$T/ache-elf-$name.c"
        cc -O2 -Wall -Wextra -Werror -o "$T/ache-elf-$name" "$T/ache-elf-$name.c"
        "$T/ache-elf-$name" "$T/ache-elf-$name.bin"
        rc=0; (cd "$T" && "$T/ache-elf-$name.bin") > /dev/null 2> "$T/ache-elf-$name.err" || rc=$?
        [ $rc -eq 1 ] && [ "$(cat "$T/ache-elf-$name.err")" = "$want" ] || { echo "FAIL elf $name rc=$rc err=$(cat "$T/ache-elf-$name.err")"; exit 1; }
    done
fi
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
printf 'fn main() { let xs = [10, 20, 30, 20] print(contains(xs, 20)) print(contains(xs, 99)) print(index_of(xs, 20)) print(last_index_of(xs, 20)) print(index_of(xs, 99)) print(last_index_of(xs, 99)) print(count(xs, 20)) print(count(xs, 99)) let ws = ["ab", "cd", "ab"] print(contains(ws, "a" + "b")) print(index_of(ws, "cd")) print(last_index_of(ws, "ab")) print(count(ws, "ab")) print(contains(ws, "zz")) let mut empty = split("", ",") print(contains(empty, "x")) print(index_of(empty, "x")) print(count(empty, "x")) print(contains("hello", "ell")) print(index_of("hello", "l")) }\n' > "$T/ache-arrsearch.ache"
"$SEED" emit-c "$T/ache-arrsearch.ache" > "$T/ache-arrsearch.c"
cc -O2 -Wall -Wextra -Werror -o "$T/ache-arrsearch" "$T/ache-arrsearch.c"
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
emit_diff "$T/ache-arrsearch.ache"
reject "contains int array string value" 'fn main() { let xs = [1, 2] print(contains(xs, "a")) }'
check_diff "$T/ache-reject.ache"
reject "index_of string array int value" 'fn main() { let ws = ["a"] print(index_of(ws, 1)) }'
check_diff "$T/ache-reject.ache"
reject "count int haystack" 'fn main() { print(count(1, 2)) }'
check_diff "$T/ache-reject.ache"
reject "last_index_of array arity" 'fn main() { let xs = [1] print(last_index_of(xs)) }'
check_diff "$T/ache-reject.ache"
# --- stdlib-str-math regression block (rebased onto 1bd0201) ---
# clamp/signum are polymorphic like abs/min/max: clamp is
# min(max(x, lo), hi) (NaN propagates, signed zeros follow min/max)
# and lo > hi traps; signum is -1/0/1 for int and float (both zeros
# are 0) and traps on NaN, which int cannot return. pow_int is
# exact (0^0 is 1), traps on a negative exponent and on overflow
# instead of wrapping. capitalize folds only the first ASCII byte;
# is_alnum is is_digit or is_alpha.
printf 'fn main() { print(clamp(5, 1, 3)) print(clamp(-5, 1, 3)) print(clamp(2, 1, 3)) print(clamp(2.5, 0.0, 2.0)) print(clamp(-1.5, 0.0, 2.0)) print(clamp(1.5, 0.0, 2.0)) let nan = 0.0 / 0.0 print(clamp(nan, 0.0, 1.0) != clamp(nan, 0.0, 1.0)) print(clamp(0.5, nan, 1.0) != clamp(0.5, nan, 1.0)) print(clamp(0.5, 0.0, nan) != clamp(0.5, 0.0, nan)) print(str_float(clamp(-0.0, 0.0, 1.0))) print(str_float(clamp(0.0, -1.0, -0.0))) print(signum(-7)) print(signum(0)) print(signum(7)) print(signum(-2.5)) print(signum(0.0)) print(signum(-0.0)) print(signum(2.5)) print(pow_int(2, 10)) print(pow_int(2, 0)) print(pow_int(0, 0)) print(pow_int(0, 5)) print(pow_int(-2, 3)) print(pow_int(-2, 62)) print(pow_int(-2, 63)) print(pow_int(10, 18)) print(pow_int(1, 9223372036854775807)) print(pow_int(-1, 9223372036854775807)) print(capitalize("hello")) print(capitalize("hELLO")) print(capitalize("Hello")) print(len(capitalize(""))) print(capitalize("9lives")) print(capitalize(" hello")) print(is_alnum(48)) print(is_alnum(57)) print(is_alnum(65)) print(is_alnum(122)) print(is_alnum(95)) print(is_alnum(32)) print(is_alnum(-1)) print(is_alnum(200)) }\n' > $T/ache-clampsign.ache
"$SEED" emit-c $T/ache-clampsign.ache > $T/ache-clampsign.c
cc -O2 -Wall -Wextra -Werror -o $T/ache-clampsign $T/ache-clampsign.c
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
0" ] || { echo "FAIL clamp/signum/pow_int/capitalize/is_alnum"; $T/ache-clampsign; exit 1; }
check_diff $T/ache-clampsign.ache
emit_diff $T/ache-clampsign.ache
for trap in 'print(clamp(1, 3, 2))' 'print(clamp(1.0, 3.0, 2.0))' 'print(signum(0.0 / 0.0))' 'print(pow_int(2, -1))' 'print(pow_int(2, 63))' 'print(pow_int(10, 19))' 'print(pow_int(-9223372036854775807 - 1, 2))'; do
    printf 'fn main() { %s }\n' "$trap" > $T/ache-clampsign-trap.ache
    "$SEED" emit-c $T/ache-clampsign-trap.ache > $T/ache-clampsign-trap.c
    cc -O2 -Wall -Wextra -Werror -o $T/ache-clampsign-trap $T/ache-clampsign-trap.c
    rc=0; $T/ache-clampsign-trap > /dev/null 2>&1 || rc=$?
    [ $rc -eq 1 ] || { echo "FAIL trap $trap rc=$rc"; exit 1; }
done
reject "clamp arity" 'fn main() { print(clamp(1, 2)) }'
check_diff $T/ache-reject.ache
reject "clamp mixed types" 'fn main() { print(clamp(1, 0, 2.0)) }'
check_diff $T/ache-reject.ache
reject "clamp string" 'fn main() { print(clamp("a", "b", "c")) }'
check_diff $T/ache-reject.ache
reject "signum string" 'fn main() { print(signum("x")) }'
check_diff $T/ache-reject.ache
reject "signum arity" 'fn main() { print(signum(1, 2)) }'
check_diff $T/ache-reject.ache
reject "pow_int float base" 'fn main() { print(pow_int(2.0, 3)) }'
check_diff $T/ache-reject.ache
reject "pow_int arity" 'fn main() { print(pow_int(2)) }'
check_diff $T/ache-reject.ache
reject "capitalize int arg" 'fn main() { print(capitalize(1)) }'
check_diff $T/ache-reject.ache
reject "is_alnum string arg" 'fn main() { print(is_alnum("a")) }'
check_diff $T/ache-reject.ache
reject "clamp redefinition" 'fn clamp(x: int, lo: int, hi: int) -> int { return x } fn main() { }'
check_diff $T/ache-reject.ache
reject "signum redefinition" 'fn signum(x: int) -> int { return x } fn main() { }'
check_diff $T/ache-reject.ache
reject "pow_int redefinition" 'fn pow_int(a: int, b: int) -> int { return a } fn main() { }'
check_diff $T/ache-reject.ache
reject "capitalize redefinition" 'fn capitalize(s: string) -> string { return s } fn main() { }'
check_diff $T/ache-reject.ache
reject "is_alnum redefinition" 'fn is_alnum(c: int) -> bool { return true } fn main() { }'
check_diff $T/ache-reject.ache

# --- trim-sides regression block (rebased onto 1bd0201) ---
# trim_start/trim_end trim one end only, with trim's whitespace
# set (space, tab, LF, CR); the other end is untouched, and an
# all-whitespace string trims to "" from either side
printf 'fn main() { print("[" + trim_start("  hi  ") + "]") print("[" + trim_end("  hi  ") + "]") print("[" + trim_start("\\t\\n hi x") + "]") print("[" + trim_end("\\t hi \\n\\r") + "]") print(len(trim_start("   "))) print(len(trim_end("   "))) print("[" + trim_start("") + "]") print("[" + trim_end("x") + "]") print(trim_start(trim_end("  hi  "))) }\n' > $T/ache-trimsides.ache
"$SEED" emit-c $T/ache-trimsides.ache > $T/ache-trimsides.c
cc -O2 -Wall -Wextra -Werror -o $T/ache-trimsides $T/ache-trimsides.c
[ "$($T/ache-trimsides)" = "[hi  ]
[  hi]
[hi x]
[	 hi]
0
0
[]
[x]
hi" ] || { echo "FAIL trim_start/trim_end"; $T/ache-trimsides; exit 1; }
check_diff $T/ache-trimsides.ache
emit_diff $T/ache-trimsides.ache
reject "trim_start int arg" 'fn main() { print(trim_start(1)) }'
check_diff $T/ache-reject.ache
reject "trim_end arity" 'fn main() { print(trim_end("a", "b")) }'
check_diff $T/ache-reject.ache
reject "trim_start redefinition" 'fn trim_start(s: string) -> string { return s } fn main() { }'
check_diff $T/ache-reject.ache
# --- promotion2 regression block (rebased onto 1bd0201) ---
reject "int compound float rhs" 'fn main() { let mut x = 1 x += 1.5 }'
reject "plain assign int to float" 'fn main() { let mut f = 1.5 f = 2 }'
reject "float compound string rhs" 'fn main() { let mut f = 1.5 f += "s" }'
# compound arithmetic promotes an int right side for a float target,
# exactly like the binary operator it desugars to (f += 1 is f = f + 1);
# the target is still read before the right side runs
printf 'struct G { f: float }\nlet mut g = G(1.5)\nlet mut gf = 0.5\nfn bump() -> int { g.f = 99.5 return 2 }\nfn main() { let mut f = 1.5 f += 1 print(f) print(f -= 1) f *= 3 print(f) f /= 3 print(f) gf += 2 print(gf) g.f += bump() print(g.f) }\n' > $T/ache-cmppromo.ache
"$SEED" emit-c $T/ache-cmppromo.ache > $T/ache-cmppromo.c
cc -O2 -Wall -Wextra -Werror -o $T/ache-cmppromo $T/ache-cmppromo.c
[ "$($T/ache-cmppromo)" = "2.5
1.5
4.5
1.5
2.5
3.5" ] || { echo "FAIL compound int-to-float promotion"; exit 1; }
check_diff $T/ache-cmppromo.ache
emit_diff $T/ache-cmppromo.ache
printf 'fn main() { let mut x = 1 x += 1.5 print(x) }\n' > $T/ache-cmppromoneg.ache
check_diff $T/ache-cmppromoneg.ache
emit_diff $T/ache-cmppromoneg.ache
# --- round-trunc regression block (rebased onto 1bd0201) ---
# round/trunc complete the floor/ceil family without libm: round
# is half away from zero, trunc drops the fraction toward zero,
# signed zero survives, 2^52-and-past values are already integral,
# nan/inf pass through, subnormals round to a signed zero
printf 'fn main() { print(round(2.5)) print(round(-2.5)) print(round(2.4)) print(round(-2.6)) print(round(0.5)) print(round(-0.5)) print(round(-0.4)) print(round(0.49999999999999994)) print(trunc(1.9)) print(trunc(-1.9)) print(trunc(-0.5)) print(trunc(0.5)) print(trunc(-0.0)) print(round(4503599627370495.5) == 4503599627370496.0) print(round(-4503599627370495.5) == -4503599627370496.0) print(trunc(parse_float("1e308"))) print(is_nan(round(0.0 / 0.0))) print(is_inf(trunc(parse_float("inf")))) print(round(parse_float("5e-324"))) print(round(parse_float("-5e-324"))) }\n' > $T/ache-roundtrunc.ache
"$SEED" emit-c $T/ache-roundtrunc.ache > $T/ache-roundtrunc.c
cc -O2 -Wall -Wextra -Werror -o $T/ache-roundtrunc $T/ache-roundtrunc.c
[ "$($T/ache-roundtrunc)" = "3.0
-3.0
2.0
-3.0
1.0
-1.0
-0.0
0.0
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
-0.0" ] || { echo "FAIL round/trunc"; $T/ache-roundtrunc; exit 1; }
check_diff $T/ache-roundtrunc.ache
emit_diff $T/ache-roundtrunc.ache
reject "round int arg" 'fn main() { print(round(1)) }'
check_diff $T/ache-reject.ache
reject "trunc arity" 'fn main() { print(trunc(1.0, 2.0)) }'
check_diff $T/ache-reject.ache
reject "round redefinition" 'fn round(x: float) -> float { return x } fn main() { }'
# --- lines regression block (rebased onto 1bd0201) ---
# lines splits on LF for read_file-shaped text: a trailing LF
# ends the last line (no empty piece), CRLF drops the CR, ""
# has no lines, a lone CR mid-line is content
printf 'fn main() { print(join(lines("a\\nb\\nc"), "|")) print(join(lines("a\\nb\\n"), "|")) print(len(lines(""))) print(len(lines("\\n"))) print(join(lines("a\\n\\n"), "|")) print(join(lines("a\\r\\nb\\r\\n"), "|")) print(len(lines("a\\rb"))) print(byte_at(lines("a\\rb")[0], 1)) print(join(lines("solo"), "|")) print(len(lines("a\\r"))) print(lines("x\\ny")[1]) }\n' > $T/ache-lines.ache
"$SEED" emit-c $T/ache-lines.ache > $T/ache-lines.c
cc -O2 -Wall -Wextra -Werror -o $T/ache-lines $T/ache-lines.c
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
y" ] || { echo "FAIL lines"; $T/ache-lines; exit 1; }
check_diff $T/ache-lines.ache
emit_diff $T/ache-lines.ache
reject "lines int arg" 'fn main() { print(len(lines(1))) }'
check_diff $T/ache-reject.ache
reject "lines arity" 'fn main() { print(len(lines("a", "b"))) }'
check_diff $T/ache-reject.ache
reject "lines redefinition" 'fn lines(s: string) -> int { return 1 } fn main() { }'
check_diff $T/ache-reject.ache
# --- bitwise2 regression block (rebased onto 1bd0201) ---
reject "float compound bitand" 'fn main() { let mut f = 5.5 f &= 2.5 }'
reject "float compound shl" 'fn main() { let mut f = 5.5 f <<= 2.5 }'
reject "string compound shl" 'fn main() { let mut s = "a" s <<= "b" }'
reject "bool compound bitor" 'fn main() { let mut b = true b |= false }'
reject "compound shl float rhs" 'fn main() { let mut x = 5 x <<= 2.0 }'
# &= |= ^= <<= >>= complete the compound assignments: int-only like
# the binary operators, shift forms keep the ache_shl/ache_shr trap,
# target read before the right side, index evaluated exactly once
printf 'struct G { s: int }\nlet mut g = G(29)\nlet mut n = 0\nfn idx() -> int { n = n + 1 return n }\nfn bump() -> int { g.s = 99 return 1 }\nfn main() { let mut x = 12 x &= 10 print(x) x |= 3 print(x) x ^= 5 print(x) print(x <<= 2) x >>= 3 print(x) let mut y = 0 - 8 y >>= 2 print(y) let mut z = 1 z <<= 63 print(z) g.s &= 12 print(g.s) g.s <<= bump() print(g.s) let mut xs = [10, 23, 30] xs[idx()] &= 12 print(xs[0]) print(xs[1]) print(xs[2]) print(n) xs[0] <<= 2 print(xs[0]) xs[2] >>= 2 print(xs[2]) xs[1] |= 8 print(xs[1]) xs[1] ^= 15 print(xs[1]) }\n' > $T/ache-cmpbit.ache
"$SEED" emit-c $T/ache-cmpbit.ache > $T/ache-cmpbit.c
cc -O2 -Wall -Wextra -Werror -o $T/ache-cmpbit $T/ache-cmpbit.c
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
check_diff $T/ache-cmpbit.ache
emit_diff $T/ache-cmpbit.ache
# the new operator spellings are pack output too: a packed module
# using them must pass info/dump validation and dump back identically
"$SEED" pack $T/ache-cmpbit.ache $T/ache-cmpbit.acheb > /dev/null
"$SEED" info $T/ache-cmpbit.acheb > /dev/null
"$SEED" dump $T/ache-cmpbit.acheb > $T/ache-cmpbit.dump
"$SEED" parse $T/ache-cmpbit.ache | diff - $T/ache-cmpbit.dump
"$SEED" lex $T/ache-cmpbit.ache > $T/ache-seed.tokens
$T/ache-lex $T/ache-cmpbit.ache > $T/ache-self.tokens
diff $T/ache-seed.tokens $T/ache-self.tokens
for tok in '&=' '|=' '^=' '<<=' '>>='; do
    grep -qF " $tok" $T/ache-seed.tokens || { echo "FAIL seed lex token $tok"; exit 1; }
    grep -qF " $tok" $T/ache-self.tokens || { echo "FAIL standalone lex token $tok"; exit 1; }
done
printf 'fn main() { let mut x = 1 x <<= 64 print(x) }\n' > $T/ache-cmpshl64.ache
"$SEED" emit-c $T/ache-cmpshl64.ache > $T/ache-cmpshl64.c
cc -O2 -Wall -Wextra -Werror -o $T/ache-cmpshl64 $T/ache-cmpshl64.c
rc=0; $T/ache-cmpshl64 > $T/ache-cmpshl64.out 2> $T/ache-cmpshl64.err || rc=$?
[ $rc -eq 1 ] && [ ! -s $T/ache-cmpshl64.out ] && grep -q "shift count out of range" $T/ache-cmpshl64.err || { echo "FAIL compound shl trap rc=$rc"; exit 1; }
check_diff $T/ache-cmpshl64.ache
emit_diff $T/ache-cmpshl64.ache
printf 'fn main() { let mut f = 5.5 f &= 2.5 print(f) }\n' > $T/ache-cmpbitfloat.ache
rc=0; "$SEED" check $T/ache-cmpbitfloat.ache 2> $T/ache-cmpbitfloat.err || rc=$?
[ $rc -eq 1 ] && grep -qF "operator needs int operands: '&='" $T/ache-cmpbitfloat.err || { echo "FAIL float compound bitand rc=$rc"; exit 1; }
check_diff $T/ache-cmpbitfloat.ache
emit_diff $T/ache-cmpbitfloat.ache
printf 'fn main() { let mut s = "a" s <<= "b" }\n' > $T/ache-cmpbitstr.ache
check_diff $T/ache-cmpbitstr.ache
emit_diff $T/ache-cmpbitstr.ache

echo "ALL TESTS PASS"
