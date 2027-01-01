#!/usr/bin/env bash
# Native subset bootstrap: checker + encoder + lower + CLI, assembled
# by markers, must rebuild itself byte for byte without a C toolchain
# after the first generation. The assembled binary is the ache CLI:
# ache build <file.ache> [-o <output>], --help and --version.
# Linux x86-64 only.
set -euo pipefail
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
# TMPDIR may be relative; pin $tmp absolute before cd "$w" below,
# or every later "$tmp/..." and the cleanup resolve inside $w.
tmp=$(cd -- "$tmp" && pwd)
trap 'rc=$?; rm -rf -- "$tmp" || true; exit "$rc"' EXIT
# Signal traps only normalize the status to 128+signal; the EXIT
# trap does the cleanup either way (same as tests/run.sh).
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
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
    cat compiler/native/cli.ache
} >"$w/native.ache"
[[ $(grep -c '^fn main()' "$w/native.ache") == 1 ]]
cp compiler/lex.ache compiler/parse.ache compiler/check.ache \
   compiler/emit.ache compiler/elf.ache compiler/native/lower.ache \
   compiler/native/cli.ache examples/*.ache "$w/"
# The vision fixture is staged under a distinct name for lex/parse
# differential coverage only; it is not runnable and must never
# collide with the real examples/hello.ache staged above.
cp examples/vision/hello.ache "$w/vision-hello.ache"
cc -O2 seed/ache.c seed/native_build.c -o "$tmp/seed"
"$tmp/seed" check "$w/native.ache"
"$tmp/seed" emit-c "$w/native.ache" >"$tmp/N0.c"
# seed/native_build.c is that emit-c with the process entry
# renamed, so ache build is the native compiler and cannot drift.
sed -e 's/^int main(int argc, char\*\* argv);$/int ache_native_main(int argc, char** argv);/' \
    -e 's/^int main(int argc, char\*\* argv) {/int ache_native_main(int argc, char** argv) {/' \
    "$tmp/N0.c" >"$tmp/N0.renamed.c"
awk 'BEGIN{p=0} /^#ifndef _XOPEN_SOURCE/{p=1} p{print}' \
    "$root/seed/native_build.c" >"$tmp/native_build.body.c"
cmp "$tmp/N0.renamed.c" "$tmp/native_build.body.c"
cc -O1 "$tmp/N0.c" -o "$tmp/N0"
cd "$w"
"$tmp/N0" build native.ache -o N1
chmod 700 N1
timeout 30 env -i PATH=/none ./N1 build native.ache -o N2
timeout 30 env -i PATH=/none ./N2 build native.ache -o N3
cmp N1 N2
cmp N2 N3
echo "PASS native fixed point: three identical generations"
# The seed's build command is the native backend: it needs no
# cc, never falls back to one, and emits the same compiler.
timeout 30 env -i PATH=/none "$tmp/seed" build native.ache -o seed-N1
cmp seed-N1 N1
shim=$tmp/seed-cc-shim
mkdir "$shim"
for tool in cc gcc clang tcc as ld; do
    cat >"$shim/$tool" <<EOF
#!/bin/sh
echo "cc shim invoked" >&2
exit 99
EOF
    chmod +x "$shim/$tool"
done
timeout 30 env -i PATH="$shim" "$tmp/seed" build hello.ache -o seed-hello.bin
[[ -x seed-hello.bin ]]
timeout 30 env -i PATH=/none ./seed-hello.bin >"$tmp/actual.out"
cmp "$tmp/actual.out" "$root/tests/hello.expected"
status=0
timeout 30 env -i PATH="$shim" "$tmp/seed" build no-such.ache -o seed-missing.bin \
    >"$tmp/cli.out" 2>"$tmp/cli.err" || status=$?
[[ $status == 2 && ! -e seed-missing.bin && ! -s "$tmp/cli.out" ]]
echo "PASS seed build uses native backend with no C toolchain"
# Compiler size and a cold self-compile of the native sources.
[[ $(stat -c %s N1) -le 5242880 ]]
[[ $(stat -c %s "$tmp/seed") -le 5242880 ]]
start=$(date +%s%N)
if command -v taskset >/dev/null; then
    timeout 10 taskset -c 0,1 env -i PATH=/none ./N1 build native.ache -o cold-N.bin
else
    timeout 10 env -i PATH=/none ./N1 build native.ache -o cold-N.bin
fi
end=$(date +%s%N)
elapsed_ms=$(( (end - start) / 1000000 ))
[[ $elapsed_ms -lt 10000 ]]
echo "PASS native compiler size and cold self-compile under 10s (${elapsed_ms}ms)"
# CLI contract: the assembled binary is the ache CLI. Usage errors
# print exactly the usage text to stderr and exit 2; --help prints
# it to stdout and exits 0. Builds write <output>.ache-tmp and
# rename it over the output, so a failed build never touches an
# existing output and never leaves the temp file behind.
mkdir cli
cd cli
cp ../arrays.ache .
cat >hello.ache <<'EOF'
fn main() {
    print("hello")
}
EOF
cat >recur.ache <<'EOF'
fn fib(n: int) -> int {
    if n < 2 { return n }
    return fib(n - 1) + fib(n - 2)
}
fn main() {
    print(fib(20))
}
EOF
printf '%s\n' \
    'usage: ache build <file.ache> [-o <output>]' \
    '       ache --version' \
    '       ache --help' >"$tmp/cli-usage.expected"
: >"$tmp/cli-empty.expected"
cli_status=0
run_cli() {
    cli_status=0
    timeout 30 env -i PATH=/none "$w/N3" "$@" \
        >"$tmp/cli.out" 2>"$tmp/cli.err" || cli_status=$?
}
# expect_cli <status> <stdout-file> <stderr-file>, exact bytes.
expect_cli() {
    [[ $cli_status == "$1" ]]
    cmp "$2" "$tmp/cli.out"
    cmp "$3" "$tmp/cli.err"
}
expect_usage_error() {
    run_cli "$@"
    expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-usage.expected"
}
# --version/-V and --help/-h: exact stdout, empty stderr, rc 0.
printf 'ache 0.1.0-dev\n' >"$tmp/cli-version.expected"
for flag in --version -V; do
    run_cli "$flag"
    expect_cli 0 "$tmp/cli-version.expected" "$tmp/cli-empty.expected"
done
for flag in --help -h; do
    run_cli "$flag"
    expect_cli 0 "$tmp/cli-usage.expected" "$tmp/cli-empty.expected"
done
# Usage errors: no args, unknown command, unknown flag, build
# with no input, -o without a value, extra positional, and an
# unknown flag after build.
expect_usage_error
expect_usage_error build
expect_usage_error build hello.ache -o
expect_usage_error build hello.ache recur.ache
# Unknown command/flag: one naming line, then the usage text.
printf 'ache: unknown command frobnicate\n' >"$tmp/cli-err.expected"
cat "$tmp/cli-usage.expected" >>"$tmp/cli-err.expected"
run_cli frobnicate
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
printf 'ache: unknown flag --bogus\n' >"$tmp/cli-err.expected"
cat "$tmp/cli-usage.expected" >>"$tmp/cli-err.expected"
run_cli --bogus
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
run_cli build hello.ache --bogus
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
echo "PASS native CLI version, help and usage errors"
# Plain builds through the CLI, then run what was built.
run_cli build hello.ache -o hello.bin
expect_cli 0 "$tmp/cli-empty.expected" "$tmp/cli-empty.expected"
[[ -x hello.bin && ! -e hello.bin.ache-tmp ]]
timeout 30 env -i PATH=/none ./hello.bin >"$tmp/actual.out"
printf 'hello\n' | cmp - "$tmp/actual.out"
run_cli build recur.ache -o recur.bin
expect_cli 0 "$tmp/cli-empty.expected" "$tmp/cli-empty.expected"
timeout 30 env -i PATH=/none ./recur.bin >"$tmp/actual.out"
printf '6765\n' | cmp - "$tmp/actual.out"
run_cli build arrays.ache -o arrays.bin
expect_cli 0 "$tmp/cli-empty.expected" "$tmp/cli-empty.expected"
timeout 30 env -i PATH=/none ./arrays.bin >"$tmp/actual.out"
cmp "$tmp/actual.out" "$root/tests/arrays.expected"
echo "PASS native CLI builds hello, recursion and arrays"
# Default output naming: foo.ache builds ./foo, an input in a
# subdirectory builds into the current directory, and an input
# without the .ache suffix gets .out appended.
cat >foo.ache <<'EOF'
fn main() {
    print(1)
}
EOF
run_cli build foo.ache
expect_cli 0 "$tmp/cli-empty.expected" "$tmp/cli-empty.expected"
[[ -x foo && ! -e foo.ache-tmp ]]
timeout 30 env -i PATH=/none ./foo >"$tmp/actual.out"
printf '1\n' | cmp - "$tmp/actual.out"
mkdir sub
cat >sub/bar.ache <<'EOF'
fn main() {
    print(2)
}
EOF
run_cli build sub/bar.ache
expect_cli 0 "$tmp/cli-empty.expected" "$tmp/cli-empty.expected"
[[ -x bar && ! -e sub/bar && ! -e bar.ache-tmp ]]
timeout 30 env -i PATH=/none ./bar >"$tmp/actual.out"
printf '2\n' | cmp - "$tmp/actual.out"
cat >prog <<'EOF'
fn main() {
    print(3)
}
EOF
run_cli build prog
expect_cli 0 "$tmp/cli-empty.expected" "$tmp/cli-empty.expected"
[[ -x prog.out && ! -e prog.out.ache-tmp ]]
timeout 30 env -i PATH=/none ./prog.out >"$tmp/actual.out"
printf '3\n' | cmp - "$tmp/actual.out"
echo "PASS native CLI default output naming"
# Missing input and a directory as input: rc 2, exact stderr,
# and no output or temp file created.
printf 'ache: cannot read nope.ache\n' >"$tmp/cli-err.expected"
run_cli build nope.ache -o nope.bin
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
[[ ! -e nope.bin && ! -e nope.bin.ache-tmp ]]
printf 'ache: cannot read ghost.ache\n' >"$tmp/cli-err.expected"
run_cli build ghost.ache
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
[[ ! -e ghost && ! -e ghost.ache-tmp ]]
mkdir indir
printf 'ache: cannot read indir\n' >"$tmp/cli-err.expected"
run_cli build indir -o indir.bin
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
[[ ! -e indir.bin && ! -e indir.bin.ache-tmp ]]
echo "PASS native CLI unreadable input"
# Bad source: rc 1 with the checker's diagnostic (exact bytes,
# as the seed reports it), empty stdout, a pre-existing output
# left byte for byte untouched, and no temp file left behind.
cat >bad.ache <<'EOF'
fn main() {
    print(sort_strings(["b", "a"]))
}
EOF
printf 'sentinel\n' >bad.bin
cp bad.bin "$tmp/cli-sentinel.expected"
run_cli build bad.ache -o bad.bin
[[ $cli_status == 1 && ! -s "$tmp/cli.out" && ! -e bad.bin.ache-tmp ]]
"$tmp/seed" check bad.ache >"$tmp/cli-err-first.out" 2>&1 || true
cmp "$tmp/cli-err-first.out" "$tmp/cli.err"
cmp bad.bin "$tmp/cli-sentinel.expected"
run_cli build bad.ache -o bad2.bin
[[ $cli_status == 1 && ! -e bad2.bin && ! -e bad2.bin.ache-tmp ]]
echo "PASS native CLI bad source keeps existing output"
# -o onto the input file itself, however it is spelled or
# reached: rc 2, exact stderr, input byte for byte unchanged.
cp hello.ache self.ache
cp self.ache "$tmp/cli-self.expected"
printf 'ache: output is the input file\n' >"$tmp/cli-err.expected"
run_cli build self.ache -o self.ache
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
cmp self.ache "$tmp/cli-self.expected"
[[ ! -e self.ache.ache-tmp ]]
run_cli build self.ache -o ./self.ache
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
cmp self.ache "$tmp/cli-self.expected"
[[ ! -e self.ache.ache-tmp ]]
run_cli build ./self.ache -o self.ache
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
cmp self.ache "$tmp/cli-self.expected"
ln -s self.ache link.ache
run_cli build self.ache -o link.ache
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
cmp self.ache "$tmp/cli-self.expected"
[[ -L link.ache && ! -e link.ache.ache-tmp ]]
run_cli build link.ache -o self.ache
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
cmp self.ache "$tmp/cli-self.expected"
[[ -L link.ache ]]
ln self.ache hard.ache
run_cli build self.ache -o hard.ache
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
cmp self.ache "$tmp/cli-self.expected"
# The temp name must not be the input either: building
# prog.ache-tmp to prog would otherwise delete the source.
cp hello.ache prog.ache-tmp
run_cli build prog.ache-tmp -o prog
expect_cli 0 "$tmp/cli-empty.expected" "$tmp/cli-empty.expected"
cmp prog.ache-tmp "$tmp/cli-self.expected"
timeout 30 env -i PATH=/none ./prog >"$tmp/actual.out"
printf 'hello\n' | cmp - "$tmp/actual.out"
[[ ! -e prog.ache-tmp1 ]]
# A pre-existing file at the temp name is left alone; the
# build takes the next suffix and cleans it up by renaming.
printf 'keep\n' >keep.bin.ache-tmp
run_cli build hello.ache -o keep.bin
expect_cli 0 "$tmp/cli-empty.expected" "$tmp/cli-empty.expected"
printf 'keep\n' | cmp - keep.bin.ache-tmp
[[ -x keep.bin && ! -e keep.bin.ache-tmp1 ]]
# A fifo as input is refused promptly, never opened.
mkfifo in.fifo
printf 'ache: cannot read in.fifo\n' >"$tmp/cli-err.expected"
run_cli build in.fifo -o fifo.bin
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
[[ ! -e fifo.bin ]]
# Paths echoed in diagnostics are escaped: no raw control
# bytes reach the terminal.
printf 'ache: cannot read miss\\x1b[31m.ache\n' >"$tmp/cli-err.expected"
run_cli build "$(printf 'miss\033[31m.ache')" -o evil.bin
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
echo "PASS native CLI refuses output onto input"
# A broken symlink squatting on the temp name must not block
# the build: file_exists cannot see it, the exclusive create
# refuses it, and the build takes the next suffix, leaving the
# symlink itself untouched.
ln -s no-such-target broken.bin.ache-tmp
run_cli build hello.ache -o broken.bin
expect_cli 0 "$tmp/cli-empty.expected" "$tmp/cli-empty.expected"
[[ -L broken.bin.ache-tmp && ! -e broken.bin.ache-tmp1 && -x broken.bin ]]
timeout 30 env -i PATH=/none ./broken.bin >"$tmp/actual.out"
printf 'hello\n' | cmp - "$tmp/actual.out"
# An input that exists but is unreadable: rc 2 cannot-read,
# probed before read_file, no output created. (Root reads
# regardless of mode bits, so skip there.)
if [[ $(id -u) != 0 ]]; then
    cp hello.ache noperm.ache
    chmod 000 noperm.ache
    printf 'ache: cannot read noperm.ache\n' >"$tmp/cli-err.expected"
    run_cli build noperm.ache -o noperm.bin
    expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
    [[ ! -e noperm.bin && ! -e noperm.bin.ache-tmp ]]
    chmod 644 noperm.ache
fi
# A 250-byte output basename leaves no room for the
# .ache-tmp suffix within the 255-byte name limit: the temp
# file falls back to a plain .ache-tmp beside it and is
# renamed away, so the build still succeeds.
long=$(head -c 250 /dev/zero | tr '\0' 'a')
run_cli build hello.ache -o "$long"
expect_cli 0 "$tmp/cli-empty.expected" "$tmp/cli-empty.expected"
[[ -x $long && ! -e .ache-tmp ]]
timeout 30 env -i PATH=/none "./$long" >"$tmp/actual.out"
printf 'hello\n' | cmp - "$tmp/actual.out"
# Output mode: temp created 0600, execute bits added, so 0711
# under umask 022 (owner read/write, execute for anyone).
old_umask=$(umask)
umask 022
run_cli build hello.ache -o mode.bin
umask "$old_umask"
expect_cli 0 "$tmp/cli-empty.expected" "$tmp/cli-empty.expected"
[[ $(stat -c %a mode.bin) == 711 ]]
echo "PASS native CLI broken-symlink temp, unreadable input, long name, mode"
# A successful rebuild replaces an existing output (and makes
# it executable), leaving no temp file behind.
printf 'sentinel\n' >rebuild.bin
run_cli build hello.ache -o rebuild.bin
expect_cli 0 "$tmp/cli-empty.expected" "$tmp/cli-empty.expected"
[[ -x rebuild.bin && ! -e rebuild.bin.ache-tmp ]]
timeout 30 env -i PATH=/none ./rebuild.bin >"$tmp/actual.out"
printf 'hello\n' | cmp - "$tmp/actual.out"
# -o into a missing directory and -o onto an existing
# directory: rc 2, exact stderr, nothing created or harmed,
# no temp file left behind.
printf 'ache: cannot write nodir/out.bin\n' >"$tmp/cli-err.expected"
run_cli build hello.ache -o nodir/out.bin
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
[[ ! -e nodir ]]
mkdir outdir
printf 'keep\n' >outdir/keep
printf 'ache: cannot write outdir\n' >"$tmp/cli-err.expected"
run_cli build hello.ache -o outdir
expect_cli 2 "$tmp/cli-empty.expected" "$tmp/cli-err.expected"
[[ -d outdir && ! -e outdir.ache-tmp ]]
printf 'keep\n' | cmp - outdir/keep
echo "PASS native CLI rebuild and unwritable output"
# No C toolchain: a cc shim that fails loudly sits alone on
# PATH. The CLI still builds, and what it built still runs.
# (The fixed-point generations above already ran under
# env -i PATH=/none.)
shim=$tmp/cc-shim
mkdir "$shim"
for tool in cc gcc clang tcc as ld objcopy strip; do
    cat >"$shim/$tool" <<EOF
#!/bin/sh
printf '%s\n' "\$0" >>"$tmp/cc-marker"
echo "cc shim invoked" >&2
exit 99
EOF
    chmod +x "$shim/$tool"
done
status=0
timeout 30 env -i PATH="$shim" cc >"$tmp/cli.out" 2>"$tmp/cli.err" \
    || status=$?
[[ $status == 99 && ! -s "$tmp/cli.out" ]]
printf 'cc shim invoked\n' | cmp - "$tmp/cli.err"
[[ -e "$tmp/cc-marker" ]]
rm "$tmp/cc-marker"
timeout 30 env -i PATH="$shim" "$w/N3" build recur.ache -o nocc.bin \
    >"$tmp/cli.out" 2>"$tmp/cli.err"
[[ ! -s "$tmp/cli.out" && ! -s "$tmp/cli.err" && -x nocc.bin ]]
[[ ! -e "$tmp/cc-marker" ]]
# A rejected build must not fall back to a toolchain either.
status=0
timeout 30 env -i PATH="$shim" "$w/N3" build bad.ache -o nocc-bad.bin \
    >"$tmp/cli.out" 2>"$tmp/cli.err" || status=$?
[[ $status == 1 && ! -e nocc-bad.bin && ! -e "$tmp/cc-marker" ]]
# Strongest check, when strace is available: the CLI process
# execs nothing and forks nothing.
if command -v strace >/dev/null; then
    strace_bin=$(command -v strace)
    timeout 30 env -i PATH=/none "$strace_bin" -f \
        -e trace=execve,execveat,fork,vfork,clone,clone3 \
        -o "$tmp/strace.log" "$w/N3" build recur.ache -o traced.bin
    [[ $(grep -c 'execve' "$tmp/strace.log") == 1 ]]
    ! grep -Eq 'fork|clone' "$tmp/strace.log"
    [[ -x traced.bin ]]
fi
timeout 30 env -i PATH="$shim" ./nocc.bin >"$tmp/actual.out" 2>"$tmp/cli.err"
printf '6765\n' | cmp - "$tmp/actual.out"
[[ ! -s "$tmp/cli.err" ]]
echo "PASS native CLI builds and runs with no C toolchain"
# The file builtins the CLI relies on, differentially
# against the C backend: probe kinds must not be swapped.
cat >fsprobe.ache <<'EOF'
fn main() {
    print(file_exists("nope"))
    print(is_file("nope"))
    print(file_size("nope"))
    print(remove_file("nope"))
    print(rename_file("nope", "x"))
    print(write_bytes("fs-a", [104, 105]))
    print(file_exists("fs-a"))
    print(is_file("fs-a"))
    print(file_size("fs-a"))
    print(file_readable("nope"))
    print(file_readable("fs-a"))
    print(file_readable("sub"))
    print(make_executable("fs-a"))
    print(file_exists("sub"))
    print(is_file("sub"))
    print(file_size("sub"))
    print(remove_file("sub"))
    print(rename_file("sub", "fs-b"))
    print(write_bytes("fs-b", [120]))
    print(rename_file("fs-a", "fs-b"))
    print(file_size("fs-b"))
    print(file_exists("fs-a"))
    print(remove_file("fs-b"))
    print(file_exists("fs-b"))
}
EOF
run_cli build fsprobe.ache -o fsprobe.bin
expect_cli 0 "$tmp/cli-empty.expected" "$tmp/cli-empty.expected"
"$tmp/seed" emit-c fsprobe.ache >fsprobe.c
cc -O1 fsprobe.c -o fsprobe.ref
mkdir fsnative fsref
cp fsprobe.bin fsnative/
cp fsprobe.ref fsref/
mkdir fsnative/sub fsref/sub
(cd fsnative && timeout 30 env -i PATH=/none ./fsprobe.bin) \
    >"$tmp/actual.out" 2>"$tmp/actual.err"
(cd fsref && timeout 30 env -i PATH=/none ./fsprobe.ref) \
    >"$tmp/reference.out" 2>"$tmp/reference.err"
cmp "$tmp/reference.out" "$tmp/actual.out"
cmp "$tmp/reference.err" "$tmp/actual.err"
echo "PASS native file builtins against C reference"
cd "$w"
# The checker decides what is legal: a program the seed rejects must
# come back from the native compiler with the same stdout, stderr
# and exit status, and leave no output file.
seed_reject() {
    local want=0 got=0
    "$tmp/seed" check "$1" </dev/null \
        >"$tmp/reference.out" 2>"$tmp/reference.err" || want=$?
    rm -f rejected.bin rejected.bin.ache-tmp
    timeout 30 env -i PATH=/none ./N3 build "$1" -o rejected.bin </dev/null \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || got=$?
    if [[ $want != 1 || $got != 1 || -e rejected.bin ||
          -e rejected.bin.ache-tmp ]] ||
       ! cmp "$tmp/reference.out" "$tmp/actual.out" ||
       ! cmp "$tmp/reference.err" "$tmp/actual.err"; then
        echo "FAIL native rejection of $1: status $got, seed $want"
        cat "$tmp/reference.err" "$tmp/actual.err"
        exit 1
    fi
}
# A non-regular output (fifo, device, directory), a
# standard-stream name, or the input itself is refused before
# anything is read or written: without the guard a fifo output
# would hang, /dev/null would report success, the ELF image
# would dump to /dev/stdout, and input == output would replace
# the source. All are IO errors (exit 2) with no binary on
# stdout, and the source survives. An existing regular output
# is replaced atomically (the rebuild rule), and a new output
# compiles and runs.
cat >outguard.ache <<'EOF'
fn main() -> int {
    print("guard")
    return 0
}
EOF
mkfifo outguard.fifo
mkdir outguard.dir
printf 'old\n' >outguard.old
for out in outguard.fifo /dev/null /dev/stdout /dev/stderr \
           outguard.dir; do
    status=0
    timeout 30 env -i PATH=/none ./N3 build outguard.ache -o "$out" \
        </dev/null >"$tmp/out" 2>"$tmp/err" || status=$?
    [[ $status == 2 && ! -s "$tmp/out" ]]
    grep -Fxq "ache: cannot write $out" "$tmp/err"
done
printf 'old\n' | cmp - outguard.old
timeout 30 env -i PATH=/none ./N3 build outguard.ache -o outguard.old
timeout 30 env -i PATH=/none ./outguard.old >"$tmp/actual.out"
printf 'guard\n' | cmp - "$tmp/actual.out"
status=0
timeout 30 env -i PATH=/none ./N3 build outguard.ache -o outguard.ache \
    </dev/null >"$tmp/out" 2>"$tmp/err" || status=$?
[[ $status == 2 && ! -s "$tmp/out" ]]
grep -Fxq "ache: output is the input file" "$tmp/err"
grep -Fq 'print("guard")' outguard.ache
mkdir "outguard$(printf '\033')[31m.dir"
status=0
timeout 30 env -i PATH=/none ./N3 build outguard.ache \
    -o "outguard$(printf '\033')[31m.dir" \
    </dev/null >"$tmp/out" 2>"$tmp/err" || status=$?
[[ $status == 2 && ! -s "$tmp/out" ]]
printf 'ache: cannot write outguard\\x1b[31m.dir\n' \
    | cmp - "$tmp/err"
timeout 30 env -i PATH=/none ./N3 build outguard.ache -o outguard.bin
timeout 30 env -i PATH=/none ./outguard.bin >"$tmp/actual.out"
printf 'guard\n' | cmp - "$tmp/actual.out"
echo "PASS native output path guard"
# The stat probes the guard uses are native builtins now, with
# the C backend's contract: follow symlinks, a missing path or
# broken symlink is false (or -1 for size), never a trap.
printf 'abcde' >statprobe.txt
mkdir statprobe.dir
mkfifo statprobe.fifo
ln -s statprobe.txt statprobe.link
ln -s no-such-target statprobe.broken
cat >statprobe.ache <<'EOF'
fn main() -> int {
    print(file_exists("statprobe.txt"))
    print(is_file("statprobe.txt"))
    print(is_dir("statprobe.txt"))
    print(file_size("statprobe.txt"))
    print(file_exists("statprobe.dir"))
    print(is_dir("statprobe.dir"))
    print(is_file("statprobe.dir"))
    print(file_size("statprobe.dir"))
    print(file_exists("statprobe.fifo"))
    print(is_file("statprobe.fifo"))
    print(is_dir("statprobe.fifo"))
    print(file_size("statprobe.fifo"))
    print(file_exists("statprobe.link"))
    print(is_file("statprobe.link"))
    print(file_size("statprobe.link"))
    print(file_exists("statprobe.broken"))
    print(is_file("statprobe.broken"))
    print(file_size("statprobe.broken"))
    print(file_exists("statprobe.missing"))
    print(file_size("statprobe.missing"))
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build statprobe.ache -o statprobe.bin
"$tmp/seed" emit-c statprobe.ache >statprobe.c
cc -O1 statprobe.c -o statprobe.ref
timeout 30 env -i PATH=/none ./statprobe.bin >"$tmp/actual.out"
timeout 30 env -i PATH=/none ./statprobe.ref >"$tmp/reference.out"
cmp "$tmp/reference.out" "$tmp/actual.out"
printf '1\n1\n0\n5\n1\n1\n0\n-1\n1\n0\n0\n-1\n1\n1\n5\n0\n0\n-1\n0\n-1\n' \
    | cmp - "$tmp/actual.out"
for src in 'fn main() -> int { print(file_exists()) return 0 }' \
           'fn main() -> int { print(is_file("a", "b")) return 0 }' \
           'fn main() -> int { print(file_size(3)) return 0 }'; do
    printf '%s\n' "$src" >statbad.ache
    seed_reject statbad.ache
done
echo "PASS native stat probes against C reference"
# write_bytes and make_executable: an IO failure is false
# (never a trap), a byte outside 0..255 traps before the file
# is touched, and make_executable adds the execute bits to the
# current mode instead of forcing 0700. One divergence from
# the C backend remains, by design: native write_bytes
# creates a new file exclusively (mode 0600, the compiler
# output protection the CLI tmp file relies on), so writing
# an existing path is false and leaves it untouched, where C
# truncates and rewrites. Both outcomes are pinned below.
cat >writebytes.ache <<'EOF'
fn main() -> int {
    print(write_bytes("wb.bin", [65, 66]))
    print(write_bytes("wb.bin", [67]))
    print(write_bytes("no-dir/x.bin", [65]))
    print(write_bytes("empty.bin", []))
    print(make_executable("wb.bin"))
    print(make_executable("missing"))
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build writebytes.ache -o writebytes.bin
"$tmp/seed" emit-c writebytes.ache >writebytes.c
cc -O1 writebytes.c -o writebytes.ref
mkdir wb-native wb-cref
(cd wb-native && timeout 30 env -i PATH=/none ../writebytes.bin \
    >"$tmp/actual.out" 2>"$tmp/actual.err")
(cd wb-cref && timeout 30 env -i PATH=/none ../writebytes.ref \
    >"$tmp/reference.out" 2>"$tmp/reference.err")
cmp "$tmp/reference.err" "$tmp/actual.err"
printf '1\n0\n0\n1\n1\n0\n' | cmp - "$tmp/actual.out"
printf '1\n1\n0\n1\n1\n0\n' | cmp - "$tmp/reference.out"
printf 'AB' | cmp - wb-native/wb.bin
printf 'C' | cmp - wb-cref/wb.bin
[[ ! -s wb-native/empty.bin ]]
[[ $(stat -c %a wb-native/wb.bin) == 711 ]]
cat >writebad.ache <<'EOF'
fn main() -> int {
    print(write_bytes("bad.bin", [65, 256]))
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build writebad.ache -o writebad.bin
"$tmp/seed" emit-c writebad.ache >writebad.c
cc -O1 writebad.c -o writebad.ref
for d in wb-native wb-cref; do
    printf 'keep' >"$d/bad.bin"
done
status=0
(cd wb-native && timeout 30 env -i PATH=/none ../writebad.bin \
    >"$tmp/actual.out" 2>"$tmp/actual.err") || status=$?
[[ $status == 1 && ! -s "$tmp/actual.out" ]]
printf 'write_bytes: byte out of range\n' | cmp - "$tmp/actual.err"
printf 'keep' | cmp - wb-native/bad.bin
status=0
(cd wb-cref && timeout 30 env -i PATH=/none ../writebad.ref \
    >"$tmp/reference.out" 2>"$tmp/reference.err") || status=$?
[[ $status == 1 ]]
cmp "$tmp/reference.err" "$tmp/actual.err"
printf 'keep' | cmp - wb-cref/bad.bin
cat >makeexec.ache <<'EOF'
fn main() -> int {
    print(make_executable("f600"))
    print(make_executable("f644"))
    print(make_executable("f777"))
    print(make_executable("f444"))
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build makeexec.ache -o makeexec.bin
"$tmp/seed" emit-c makeexec.ache >makeexec.c
cc -O1 makeexec.c -o makeexec.ref
for d in wb-native wb-cref; do
    for m in 600 644 777 444; do
        printf 'x' >"$d/f$m"
        chmod "$m" "$d/f$m"
    done
done
(cd wb-native && timeout 30 env -i PATH=/none ../makeexec.bin \
    >"$tmp/actual.out" 2>"$tmp/actual.err")
(cd wb-cref && timeout 30 env -i PATH=/none ../makeexec.ref \
    >"$tmp/reference.out" 2>"$tmp/reference.err")
cmp "$tmp/reference.out" "$tmp/actual.out"
for m in 600 644 777 444; do
    [[ $(stat -c %a "wb-native/f$m") == $(stat -c %a "wb-cref/f$m") ]]
done
[[ $(stat -c %a wb-native/f600) == 711 ]]
[[ $(stat -c %a wb-native/f644) == 755 ]]
[[ $(stat -c %a wb-native/f777) == 777 ]]
[[ $(stat -c %a wb-native/f444) == 555 ]]
# The standard-stream names are the streams themselves, as in
# the C backend: /dev/stdout and /dev/stderr write to fd 1 and
# 2 without reopening (a redirected file must not be truncated),
# and /dev/stdin is false with the input file untouched.
cat >writestd.ache <<'EOF'
fn main() -> int {
    print("before")
    print(write_bytes("/dev/stdout", [88, 10]))
    print(write_bytes("/dev/stderr", [89, 10]))
    print(write_bytes("/dev/stdin", [90, 10]))
    print("after")
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build writestd.ache -o writestd.bin
"$tmp/seed" emit-c writestd.ache >writestd.c
cc -O1 writestd.c -o writestd.ref
printf 'stdin-data\n' >wb-native/stdin.txt
printf 'stdin-data\n' >wb-cref/stdin.txt
(cd wb-native && timeout 30 env -i PATH=/none ../writestd.bin \
    <stdin.txt >"$tmp/actual.out" 2>"$tmp/actual.err")
(cd wb-cref && timeout 30 env -i PATH=/none ../writestd.ref \
    <stdin.txt >"$tmp/reference.out" 2>"$tmp/reference.err")
cmp "$tmp/reference.out" "$tmp/actual.out"
cmp "$tmp/reference.err" "$tmp/actual.err"
printf 'before\nX\n1\n1\n0\nafter\n' | cmp - "$tmp/actual.out"
printf 'Y\n' | cmp - "$tmp/actual.err"
printf 'stdin-data\n' | cmp - wb-native/stdin.txt
echo "PASS native write_bytes and make_executable against C reference"
# Differential: native lex/parse against the seed.
for op in lex parse; do
    timeout 30 env -i PATH=/none ./N3 build "$op.ache" -o "$op.bin"
    for f in lex.ache parse.ache check.ache emit.ache elf.ache native.ache \
             arrays.ache enums.ache fib.ache globals.ache hello.ache \
             io.ache maps.ache match.ache strings.ache structs.ache types.ache \
             vision-hello.ache; do
        "$tmp/seed" "$op" "$f" >"$tmp/reference.out"
        timeout 30 env -i PATH=/none "./$op.bin" "$f" >"$tmp/actual.out"
        cmp "$tmp/reference.out" "$tmp/actual.out"
    done
done
echo "PASS native lex/parse differential against seed"
cat >recur.ache <<'EOF'
fn fib(n: int) -> int {
    if n < 2 { return n }
    return fib(n - 1) + fib(n - 2)
}
fn main() -> int {
    print(fib(20))
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build recur.ache -o recur.bin
timeout 30 env -i PATH=/none ./recur.bin >"$tmp/actual.out"
printf '6765\n' | cmp - "$tmp/actual.out"
timeout 30 env -i PATH=/none ./N3 build arrays.ache -o arrays.bin
timeout 30 env -i PATH=/none ./arrays.bin >"$tmp/actual.out"
cmp "$tmp/actual.out" "$root/tests/arrays.expected"
timeout 30 env -i PATH=/none ./N3 build hello.ache -o hello.bin
timeout 30 env -i PATH=/none ./hello.bin >"$tmp/actual.out"
cmp "$tmp/actual.out" "$root/tests/hello.expected"
echo "PASS native recursion, arrays and hello"
# Selective runtime emission: a product carries only the rt
# helpers it reaches, closed over helper-to-helper references.
# File size cannot show this for small programs (the data page
# pads every product to 4104 bytes), so assert on the RX
# segment's p_filesz, the first program header's size field.
# Before selective emission recur's RX segment was about
# 21.5 KB and hello's about 21.2 KB (the full 114-helper
# runtime); the bounds below sit far under those and above
# the selective sizes (recur about 1.6 KB, hello about
# 1.2 KB) with margin on both sides.
rx_size() {
    local phoff
    phoff=$(od -An -tu8 -j 32 -N 8 "$1" | tr -d ' ')
    od -An -tu8 -j $((phoff + 32)) -N 8 "$1" | tr -d ' '
}
cat >hello-small.ache <<'EOF'
fn main() -> int { print("hi") return 0 }
EOF
timeout 30 env -i PATH=/none ./N3 build hello-small.ache -o hello-small.bin
timeout 30 env -i PATH=/none ./hello-small.bin >"$tmp/actual.out"
printf 'hi\n' | cmp - "$tmp/actual.out"
[[ $(rx_size recur.bin) -lt 3000 ]]
[[ $(rx_size hello-small.bin) -lt 2000 ]]
# File size only moves at page crossings: a 1500-byte literal
# plus the full runtime spills past one page; with only print
# retained it fits one page again.
awk 'BEGIN { printf "fn main() -> int { print(\""; for (i = 0; i < 1500; i++) printf "a"; print "\") return 0 }" }' >biglit.ache
timeout 30 env -i PATH=/none ./N3 build biglit.ache -o biglit.bin
timeout 30 env -i PATH=/none ./biglit.bin >"$tmp/actual.out"
[[ $(wc -c <"$tmp/actual.out") == 1501 ]]
[[ $(wc -c <biglit.bin) == 4104 ]]
echo "PASS native selective runtime sizes"
# Closure probes: each program reaches a helper only through
# another helper, so a missing dependency edge either fails
# the compile (undefined label) or breaks the run. contains
# delegates to index_of, join walks the array and
# concatenates, copy(map) clones through alloc and memcpy,
# sort_strings compares through strcmp, env_has shares the
# env lookup helper, and the float print path runs through
# the registered float runtime into the string helpers.
cat >closure.ache <<'EOF'
fn main() -> int {
    if contains("hello", "ell") { print("contains") }
    let parts = ["a", "b"]
    print(join(parts, ""))
    let mut m = map_new()
    map_set(m, "a", 1)
    let mut c = copy(m)
    map_set(c, "a", 2)
    print(map_get(m, "a"))
    print(map_get(c, "a"))
    let mut words = ["pear", "apple", "fig"]
    sort_strings(words)
    print(join(words, ""))
    print(parse_float("2.5") + 1.25)
    print(str_float(0.1))
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build closure.ache -o closure.bin
timeout 30 env -i PATH=/none ./closure.bin >"$tmp/actual.out"
printf 'contains\nab\n1\n2\napplefigpear\n3.75\n0.1\n' | cmp - "$tmp/actual.out"
# read_line alone must still pull the shared stdin body in
# through rt[121]; read_stdin alone stands on its own.
printf 'fn main() -> int { print(read_line()) return 0 }\n' >stdin-line.ache
timeout 30 env -i PATH=/none ./N3 build stdin-line.ache -o stdin-line.bin
printf 'only line\n' | timeout 30 env -i PATH=/none ./stdin-line.bin >"$tmp/actual.out"
printf 'only line\n\n' | cmp - "$tmp/actual.out"
printf 'fn main() -> int { print(read_stdin()) return 0 }\n' >stdin-all.ache
timeout 30 env -i PATH=/none ./N3 build stdin-all.ache -o stdin-all.bin
printf 'only stdin\n' | timeout 30 env -i PATH=/none ./stdin-all.bin >"$tmp/actual.out"
printf 'only stdin\n\n' | cmp - "$tmp/actual.out"
# Trap-only paths, print-free: each trap carries its own
# message, as in the C backend.
for probe in index arg div; do
    case $probe in
        index) body='let a = [1] return a[5]' want='index out of bounds: 5 (len 1)' ;;
        arg) body='let s = arg(9) return 0' want='arg index out of bounds' ;;
        div) body='return 1 / 0' want='division by zero' ;;
    esac
    printf 'fn main() -> int { %s return 0 }\n' "$body" >trap-$probe.ache
    timeout 30 env -i PATH=/none ./N3 build trap-$probe.ache -o trap-$probe.bin
    status=0
    timeout 30 env -i PATH=/none ./trap-$probe.bin \
        >"$tmp/out" 2>"$tmp/err" || status=$?
    [[ $status != 0 ]]
    grep -Fxq "$want" "$tmp/err"
done
echo "PASS native selective runtime closure"
# Array search shares the string search names: contains,
# index_of, last_index_of and count over int and string
# elements, absent answers and empty arrays included, through
# the one gated rt[126] helper.
cat >arr-search.ache <<'EOF'
fn main() -> int {
    let a = [5, 6, 5]
    print(contains(a, 6))
    print(contains(a, 9))
    print(index_of(a, 5))
    print(last_index_of(a, 5))
    print(count(a, 5))
    print(index_of(a, 9))
    let s = ["pear", "apple", "pear"]
    print(contains(s, "apple"))
    print(last_index_of(s, "pear"))
    print(count(s, "fig"))
    let mut e = [1]
    pop(e)
    print(contains(e, 1))
    print(last_index_of(e, 1))
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build arr-search.ache -o arr-search.bin
timeout 30 env -i PATH=/none ./arr-search.bin >"$tmp/actual.out"
printf '1\n0\n0\n2\n2\n-1\n1\n2\n0\n0\n-1\n' | cmp - "$tmp/actual.out"
echo "PASS native array search"
# A program that reaches many helpers keeps a large runtime:
# its RX segment stays well above the small-program bounds,
# guarding against over-pruning.
cat >everything.ache <<'EOF'
fn main() -> int {
    let mut a = [10, 20, 30]
    push(a, 40)
    print(a[0] + a[3])
    print(len(a))
    let s = "hello" + " world"
    print(s)
    print(len(s))
    if s == "hello world" { print("eq") }
    print(str(42))
    print(slice(s, 0, 5))
    print(byte_at(s, 1))
    print(chr(65))
    print(17 / 5)
    print(17 % 5)
    print(1 << 4)
    print(256 >> 4)
    if is_digit(53) { print("digit") }
    if contains(s, "wor") { print("contains") }
    let mut parts = split("", ",")
    push(parts, "x")
    push(parts, "y")
    print(join(parts, ""))
    print(arg_count())
    print(arg(0))
    print(read_file("everything-input.txt"))
    let mut out = [72, 105, 10]
    if write_bytes("everything-out.bin", out) { print("wrote") }
    if make_executable("everything-out.bin") { print("chmod") }
    eprint("to stderr")
    return 0
}
EOF
printf 'file-content' >everything-input.txt
timeout 30 env -i PATH=/none ./N3 build everything.ache -o everything.bin
timeout 30 env -i PATH=/none ./everything.bin >"$tmp/actual.out" 2>"$tmp/err"
grep -Fxq 'xy' "$tmp/actual.out"
grep -Fxq 'file-content' "$tmp/actual.out"
grep -Fxq 'to stderr' "$tmp/err"
[[ $(rx_size everything.bin) -gt 4000 ]]
echo "PASS native everything program keeps full runtime"
# An index assignment resolves its element after the right side
# runs (a push there may move the buffer), and main's int return
# is the process exit code.
cat >grow.ache <<'EOF'
let mut a = [1]
fn grow() -> int {
    let mut i = 0
    while i < 100 { push(a, i) i += 1 }
    return 99
}
fn main() -> int {
    a[0] = grow()
    print(a[0])
    return 3
}
EOF
timeout 30 env -i PATH=/none ./N3 build grow.ache -o grow.bin
status=0
timeout 30 env -i PATH=/none ./grow.bin >"$tmp/actual.out" || status=$?
[[ $status == 3 ]]
printf '99\n' | cmp - "$tmp/actual.out"
echo "PASS native index assignment after growth and main exit code"
# for-in walks a snapshot of the elements taken at entry, like
# the C backend: overwriting later elements or pushing inside
# the body cannot change what is visited.
cat >forsnap.ache <<'EOF'
fn main() -> int {
    let mut a = [10, 20, 30, 40, 50]
    let mut i = 0
    for x in a {
        print(x)
        if i < 4 { a[i + 1] = 99 }
        i += 1
    }
    let mut b = ["a", "b", "c"]
    for y in b {
        print(y)
        push(b, "z")
    }
    print(len(b))
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build forsnap.ache -o forsnap.bin
timeout 30 env -i PATH=/none ./forsnap.bin >"$tmp/actual.out"
"$tmp/seed" check forsnap.ache >/dev/null
"$tmp/seed" emit-c forsnap.ache >"$tmp/forsnap.c"
cc -O1 "$tmp/forsnap.c" -o "$tmp/forsnap.ref"
"$tmp/forsnap.ref" >"$tmp/reference.out"
cmp "$tmp/reference.out" "$tmp/actual.out"
printf '10\n20\n30\n40\n50\na\nb\nc\n6\n' | cmp - "$tmp/actual.out"
echo "PASS native for-in element snapshot differential"
# split("", ",") is the empty array, matching the C backend.
cat >split.ache <<'EOF'
fn main() -> int {
    let mut parts = split("", ",")
    print(len(parts))
    push(parts, "x")
    print(len(parts))
    print(join(parts, ""))
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build split.ache -o split.bin
timeout 30 env -i PATH=/none ./split.bin >"$tmp/actual.out"
"$tmp/seed" check split.ache >/dev/null
"$tmp/seed" emit-c split.ache >"$tmp/split.c"
cc -O1 "$tmp/split.c" -o "$tmp/split.ref"
"$tmp/split.ref" >"$tmp/reference.out"
cmp "$tmp/reference.out" "$tmp/actual.out"
printf '0\n1\nx\n' | cmp - "$tmp/actual.out"
echo "PASS native split empty string differential"
# index_of, lower and replace match the C backend, including
# empty-needle and overlap cases the checker relies on.
cat >strbuiltins.ache <<'EOF'
fn main() -> int {
    print(index_of("hello", "ll"))
    print(index_of("hello", "z"))
    print(index_of("hello", ""))
    print(index_of("", ""))
    print(index_of("", "a"))
    print(index_of("ab", "abc"))
    print(index_of("aaaa", "aa"))
    let s = "AbC xYz"
    print(lower(s))
    print(s)
    print(lower("@AZ[\\]^_`az"))
    print(len(lower("HELLO")))
    print(replace("aaa", "aa", "b"))
    print(replace("hello world", "o", "0"))
    print(replace("abc", "", "x"))
    print(replace("abc", "z", "x"))
    print(replace("a-b-c", "-", ""))
    print(replace("mississippi", "ss", "SS"))
    print(replace("hello", "l", "L") + "!")
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build strbuiltins.ache -o strbuiltins.bin
timeout 30 env -i PATH=/none ./strbuiltins.bin >"$tmp/actual.out"
"$tmp/seed" check strbuiltins.ache >/dev/null
"$tmp/seed" emit-c strbuiltins.ache >"$tmp/strbuiltins.c"
cc -O1 "$tmp/strbuiltins.c" -o "$tmp/strbuiltins.ref"
"$tmp/strbuiltins.ref" >"$tmp/reference.out"
cmp "$tmp/reference.out" "$tmp/actual.out"
printf '2\n-1\n0\n0\n-1\n-1\n0\nabc xyz\nAbC xYz\n@az[\\]^_`az\n5\nba\nhell0 w0rld\nabc\nabc\nabc\nmiSSiSSippi\nheLLo!\n' \
    | cmp - "$tmp/actual.out"
echo "PASS native index_of lower replace differential"
# The search family is polymorphic like the C backend: strings
# search for a substring (last_index_of and count included,
# empty-needle and non-overlapping-count cases), arrays for an
# element of their own kind, empty arrays included.
cat >search.ache <<'EOF'
fn main() -> int {
    print(last_index_of("abca", "a"))
    print(last_index_of("abca", "z"))
    print(last_index_of("abc", ""))
    print(last_index_of("", ""))
    print(last_index_of("", "a"))
    print(last_index_of("aaaa", "aa"))
    print(count("aaa", "aa"))
    print(count("aaaa", "aa"))
    print(count("abc", ""))
    print(count("", ""))
    print(count("", "a"))
    print(count("mississippi", "ss"))
    let a = [5, 6, 5, 6, 5]
    print(contains(a, 6))
    print(contains(a, 9))
    print(index_of(a, 5))
    print(index_of(a, 9))
    print(last_index_of(a, 5))
    print(last_index_of(a, 9))
    print(count(a, 5))
    print(count(a, 9))
    let s = ["x", "y", "x"]
    print(contains(s, "y"))
    print(contains(s, "z"))
    print(index_of(s, "x"))
    print(last_index_of(s, "x"))
    print(count(s, "x"))
    print(contains([], 1))
    print(index_of([], 1))
    print(last_index_of([], 1))
    print(count([], 1))
    print(contains(split("", ","), "x"))
    print(count(split("", ","), "x"))
    let mut big = [0]
    let mut i = 0
    while i < 10000 { push(big, i % 7) i += 1 }
    print(count(big, 3))
    print(last_index_of(big, 6))
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build search.ache -o search.bin
timeout 30 env -i PATH=/none ./search.bin >"$tmp/actual.out"
"$tmp/seed" check search.ache >/dev/null
"$tmp/seed" emit-c search.ache >"$tmp/search.c"
cc -O1 "$tmp/search.c" -o "$tmp/search.ref"
"$tmp/search.ref" >"$tmp/reference.out"
cmp "$tmp/reference.out" "$tmp/actual.out"
echo "PASS native search family differential"
# upper, trim, trim_chars, is_alpha and is_space match the C
# backend: ASCII-only case folding (high bytes pass through),
# the trim/is_space set is exactly {space, tab, LF, CR} --
# vertical tab and form feed are not space -- an empty cutset
# is the identity, and the predicates answer false outside
# their byte ranges, negative and oversized inputs included.
cat >trimcase.ache <<'EOF'
fn bit(b: bool) -> int {
    if b { return 1 }
    return 0
}
fn main() -> int {
    print("[" + upper("") + "]")
    let s = "AbC xYz09!@"
    print(upper(s))
    print(s)
    print(upper("@az[\\]^_`az{"))
    let hi = upper(chr(200) + "a" + chr(255) + "z")
    print(len(hi))
    print(byte_at(hi, 0))
    print(byte_at(hi, 1))
    print(byte_at(hi, 2))
    print(byte_at(hi, 3))
    print("[" + trim("") + "]")
    print(len(trim(" \t\n\r ")))
    print("[" + trim(" \t hello world \r\n") + "]")
    print("[" + trim("  a b  ") + "]")
    let vt = trim(chr(11) + "x" + chr(12))
    print(len(vt))
    print(byte_at(vt, 0))
    print(byte_at(vt, 2))
    print("[" + trim_chars("", "xy") + "]")
    print("[" + trim_chars(" hello ", "") + "]")
    print("[" + trim_chars("xyxhelloxy", "xy") + "]")
    print(len(trim_chars("aaa", "a")))
    print("[" + trim_chars("aabbaa", "ab") + "]")
    print("[" + trim_chars("abca", "ac") + "]")
    print("[" + trim_chars(" \t a \t", " \t") + "]")
    print(bit(is_alpha(64)))
    print(bit(is_alpha(65)))
    print(bit(is_alpha(90)))
    print(bit(is_alpha(91)))
    print(bit(is_alpha(96)))
    print(bit(is_alpha(97)))
    print(bit(is_alpha(122)))
    print(bit(is_alpha(123)))
    print(bit(is_alpha(48)))
    print(bit(is_alpha(0)))
    print(bit(is_alpha(0 - 1)))
    print(bit(is_alpha(256)))
    print(bit(is_space(8)))
    print(bit(is_space(9)))
    print(bit(is_space(10)))
    print(bit(is_space(11)))
    print(bit(is_space(12)))
    print(bit(is_space(13)))
    print(bit(is_space(31)))
    print(bit(is_space(32)))
    print(bit(is_space(33)))
    print(bit(is_space(0)))
    print(bit(is_space(0 - 32)))
    print(bit(is_space(288)))
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build trimcase.ache -o trimcase.bin
timeout 30 env -i PATH=/none ./trimcase.bin >"$tmp/actual.out"
"$tmp/seed" check trimcase.ache >/dev/null
"$tmp/seed" emit-c trimcase.ache >"$tmp/trimcase.c"
cc -O1 "$tmp/trimcase.c" -o "$tmp/trimcase.ref"
"$tmp/trimcase.ref" >"$tmp/reference.out"
cmp "$tmp/reference.out" "$tmp/actual.out"
printf '[]\nABC XYZ09!@\nAbC xYz09!@\n@AZ[\\]^_`AZ{\n4\n200\n65\n255\n90\n[]\n0\n[hello world]\n[a b]\n3\n11\n12\n[]\n[ hello ]\n[hello]\n0\n[]\n[b]\n[a]\n0\n1\n1\n0\n0\n1\n1\n0\n0\n0\n0\n0\n0\n1\n1\n0\n0\n1\n0\n1\n0\n0\n0\n0\n' \
    | cmp - "$tmp/actual.out"
echo "PASS native upper trim trim_chars is_alpha is_space differential"
# starts_with, ends_with, index_of_from, repeat, pad_left,
# pad_right and parse_int match the C backend, including the
# empty-string, empty-needle/pad, already-wide, negative
# count/width and INT64_MIN/MAX edges. The probe helper
# compares stdout, stderr and exit status against the C
# reference, so the trap cases below pin all three.
strsearch_probe() {
    local name=$1
    local want=${2:-0}
    timeout 30 env -i PATH=/none ./N3 build "$name.ache" -o "$name.bin"
    "$tmp/seed" check "$name.ache" >/dev/null
    "$tmp/seed" emit-c "$name.ache" >"$name.c"
    cc -O1 "$name.c" -o "$name.ref"
    probe_status=0
    timeout 30 env -i PATH=/none "./$name.bin" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || probe_status=$?
    probe_ref_status=0
    timeout 30 env -i PATH=/none "./$name.ref" \
        >"$tmp/reference.out" 2>"$tmp/reference.err" \
        || probe_ref_status=$?
    [[ $probe_status == "$want" && $probe_ref_status == "$want" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
}
cat >strsearchbuild.ache <<'EOF'
fn main() -> int {
    print(starts_with("hello", "he"))
    print(starts_with("hello", "lo"))
    print(starts_with("hello", ""))
    print(starts_with("", ""))
    print(starts_with("", "a"))
    print(starts_with("ab", "abc"))
    print(starts_with("abc", "abc"))
    print(starts_with("Hello", "he"))
    print(ends_with("hello", "lo"))
    print(ends_with("hello", "he"))
    print(ends_with("hello", ""))
    print(ends_with("", ""))
    print(ends_with("", "a"))
    print(ends_with("ab", "abc"))
    print(ends_with("abc", "abc"))
    print(ends_with("hello", "llo"))
    print(ends_with("hello", "xlo"))
    print(index_of_from("hello world", "o", 0))
    print(index_of_from("hello world", "o", 5))
    print(index_of_from("hello", "l", 2))
    print(index_of_from("hello", "l", 3))
    print(index_of_from("hello", "l", 4))
    print(index_of_from("hello", "", 0))
    print(index_of_from("hello", "", 5))
    print(index_of_from("", "", 0))
    print(index_of_from("", "a", 0))
    print(index_of_from("aaaa", "aa", 1))
    print(index_of_from("aaaa", "aa", 3))
    print(index_of_from("abc", "abcd", 0))
    print("[" + repeat("ab", 3) + "]")
    print("[" + repeat("ab", 1) + "]")
    print("[" + repeat("ab", 0) + "]")
    print("[" + repeat("ab", -1) + "]")
    print("[" + repeat("", 5) + "]")
    print("[" + repeat("", 9223372036854775807) + "]")
    print("[" + repeat("x", 5) + "]")
    print(len(repeat("abc", 1000)))
    print("[" + pad_left("42", 5, "0") + "]")
    print("[" + pad_left("42", 5, "ab") + "]")
    print("[" + pad_left("42", 2, "0") + "]")
    print("[" + pad_left("42", 1, "0") + "]")
    print("[" + pad_left("42", 0, "") + "]")
    print("[" + pad_left("42", -3, "") + "]")
    print("[" + pad_left("", 3, "xy") + "]")
    print("[" + pad_left("x", 1, "") + "]")
    print(len(pad_left("x", 1000, "ab")))
    print("[" + pad_right("42", 5, "0") + "]")
    print("[" + pad_right("42", 5, "ab") + "]")
    print("[" + pad_right("42", 2, "0") + "]")
    print("[" + pad_right("", 3, "xy") + "]")
    print("[" + pad_right("hi", 6, ".") + "]")
    print(parse_int("0"))
    print(parse_int("42"))
    print(parse_int("  -17  "))
    print(parse_int("+8"))
    print(parse_int("\t\n 123 \r"))
    print(parse_int("007"))
    print(parse_int("-0"))
    print(parse_int("9223372036854775807"))
    print(parse_int("-9223372036854775808"))
    print(parse_int("  +0009"))
    print(parse_int(str(-123)))
    print(starts_with(repeat("ab", 3), "aba"))
    print("[" + pad_left(str(parse_int("7")), 3, "0") + "]")
    print(index_of_from(repeat("ab", 4), "ba", 3))
    let s = "hello"
    print(starts_with(s, slice(s, 0, 2)))
    print(ends_with(s, slice(s, 3, 5)))
    if ends_with(s, "lo") { print("yes") } else { print("no") }
    return 0
}
EOF
strsearch_probe strsearchbuild
printf '1\n0\n1\n1\n0\n0\n1\n0\n1\n0\n1\n1\n0\n0\n1\n1\n0\n4\n7\n2\n3\n-1\n0\n5\n0\n-1\n1\n-1\n-1\n[ababab]\n[ab]\n[]\n[]\n[]\n[]\n[xxxxx]\n3000\n[00042]\n[aba42]\n[42]\n[42]\n[42]\n[42]\n[xyx]\n[x]\n1000\n[42000]\n[42aba]\n[42]\n[xyx]\n[hi....]\n0\n42\n-17\n8\n123\n7\n0\n9223372036854775807\n-9223372036854775808\n9\n-123\n1\n[007]\n3\n1\n1\nyes\n' \
    | cmp - "$tmp/actual.out"
echo "PASS native string search/build differential"
# Runtime traps print the C backend's exact message and
# exit 1, after whatever stdout already went out. An empty
# pad is reported before an over-large width, as in C.
while IFS='|' read -r name msg src; do
    printf '%s\n' "$src" >"strtrap-$name.ache"
    strsearch_probe "strtrap-$name" 1
    printf 'before\n' | cmp - "$tmp/actual.out"
    printf '%s\n' "$msg" | cmp - "$tmp/actual.err"
done <<'TRAP_EOF'
parse-empty|parse_int: invalid integer|fn main() -> int { print("before") print(parse_int("")) return 0 }
parse-sign|parse_int: invalid integer|fn main() -> int { print("before") print(parse_int("  +")) return 0 }
parse-trailing|parse_int: invalid integer|fn main() -> int { print("before") print(parse_int("12x")) return 0 }
parse-internal|parse_int: invalid integer|fn main() -> int { print("before") print(parse_int("1 2")) return 0 }
parse-over|parse_int: integer out of range|fn main() -> int { print("before") print(parse_int("9223372036854775808")) return 0 }
parse-under|parse_int: integer out of range|fn main() -> int { print("before") print(parse_int("-9223372036854775809")) return 0 }
parse-huge|parse_int: integer out of range|fn main() -> int { print("before") print(parse_int("99999999999999999999999999")) return 0 }
index-high|index_of_from out of bounds|fn main() -> int { print("before") print(index_of_from("hello", "l", 6)) return 0 }
index-neg|index_of_from out of bounds|fn main() -> int { print("before") print(index_of_from("hello", "l", -1)) return 0 }
index-empty|index_of_from out of bounds|fn main() -> int { print("before") print(index_of_from("", "", 1)) return 0 }
repeat-large|repeat: result too large|fn main() -> int { print("before") print(repeat("ab", 4611686018427387904)) return 0 }
repeat-max|repeat: result too large|fn main() -> int { print("before") print(repeat("a", 9223372036854775807)) return 0 }
pad-left-empty|pad_left: empty pad|fn main() -> int { print("before") print(pad_left("x", 5, "")) return 0 }
pad-right-empty|pad_right: empty pad|fn main() -> int { print("before") print(pad_right("", 1, "")) return 0 }
pad-left-large|pad_left: result too large|fn main() -> int { print("before") print(pad_left("x", 4611686018427387904, "ab")) return 0 }
pad-right-large|pad_right: result too large|fn main() -> int { print("before") print(pad_right("x", 4611686018427387904, "ab")) return 0 }
pad-left-empty-large|pad_left: empty pad|fn main() -> int { print("before") print(pad_left("x", 4611686018427387904, "")) return 0 }
pad-right-empty-large|pad_right: empty pad|fn main() -> int { print("before") print(pad_right("x", 4611686018427387904, "")) return 0 }
TRAP_EOF
echo "PASS native string search/build traps"
# path_join, path_dir, path_base, path_ext and path_stem match
# the C backend: pure '/' string work with no "." or ".."
# normalization, an absolute second argument replaces the
# first, trailing slashes trim before dir/base/ext/stem scan,
# repeated slashes before the base collapse in path_dir, and
# leading dots of the base name are not an extension.
cat >pathbuiltins.ache <<'EOF'
fn main() -> int {
    print("[" + path_join("a", "b") + "]")
    print("[" + path_join("a//", "b") + "]")
    print("[" + path_join("/", "b") + "]")
    print("[" + path_join("//", "b") + "]")
    print("[" + path_join("a", "/b") + "]")
    print("[" + path_join("", "b") + "]")
    print("[" + path_join("a", "") + "]")
    print("[" + path_join("a//", "") + "]")
    print("[" + path_join("/", "") + "]")
    print("[" + path_join("", "") + "]")
    print("[" + path_join("", "/") + "]")
    print("[" + path_join("a", "b/c") + "]")
    print("[" + path_join("a/b", "..") + "]")
    print("[" + path_join(".", "b") + "]")
    print("[" + path_join("a", ".") + "]")
    print("[" + path_join("//", "/x") + "]")
    print("[" + path_join("a", "b/") + "]")
    print("[" + path_join("/a/", "b") + "]")
    print("[" + path_dir("a/b.txt") + "]")
    print("[" + path_dir("b.txt") + "]")
    print("[" + path_dir("/b.txt") + "]")
    print("[" + path_dir("a/b/") + "]")
    print("[" + path_dir("a//b") + "]")
    print("[" + path_dir("/") + "]")
    print("[" + path_dir("//") + "]")
    print("[" + path_dir("") + "]")
    print("[" + path_dir("a/b/c") + "]")
    print("[" + path_dir("/a/b") + "]")
    print("[" + path_dir("a//") + "]")
    print("[" + path_dir("///a") + "]")
    print("[" + path_dir("a///b///") + "]")
    print("[" + path_base("a/b.txt") + "]")
    print("[" + path_base("a/b/") + "]")
    print("[" + path_base("/") + "]")
    print("[" + path_base("") + "]")
    print("[" + path_base("b.txt") + "]")
    print("[" + path_base("//a//") + "]")
    print("[" + path_base(".") + "]")
    print("[" + path_base("..") + "]")
    print("[" + path_ext("a/b.txt") + "]")
    print("[" + path_ext("a/b") + "]")
    print("[" + path_ext(".gitignore") + "]")
    print("[" + path_ext("a/.gitignore") + "]")
    print("[" + path_ext("..") + "]")
    print("[" + path_ext("a/..txt") + "]")
    print("[" + path_ext("a.tar.gz") + "]")
    print("[" + path_ext("a.") + "]")
    print("[" + path_ext(".a.b") + "]")
    print("[" + path_ext("a.b/c") + "]")
    print("[" + path_ext("a.b/c.d") + "]")
    print("[" + path_ext("x/y.z/") + "]")
    print("[" + path_ext("") + "]")
    print("[" + path_ext("/") + "]")
    print("[" + path_ext(".a") + "]")
    print("[" + path_stem("a/b.txt") + "]")
    print("[" + path_stem("a/b") + "]")
    print("[" + path_stem(".gitignore") + "]")
    print("[" + path_stem("a.tar.gz") + "]")
    print("[" + path_stem("a.") + "]")
    print("[" + path_stem(".a.b") + "]")
    print("[" + path_stem("..") + "]")
    print("[" + path_stem("") + "]")
    print("[" + path_stem("/") + "]")
    print("[" + path_stem("a.b/c") + "]")
    print("[" + path_stem("x/y.z/") + "]")
    print("[" + path_stem("..txt") + "]")
    print("[" + path_stem(".a") + "]")
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build pathbuiltins.ache -o pathbuiltins.bin
timeout 30 env -i PATH=/none ./pathbuiltins.bin >"$tmp/actual.out"
"$tmp/seed" check pathbuiltins.ache >/dev/null
"$tmp/seed" emit-c pathbuiltins.ache >"$tmp/pathbuiltins.c"
cc -O1 "$tmp/pathbuiltins.c" -o "$tmp/pathbuiltins.ref"
"$tmp/pathbuiltins.ref" >"$tmp/reference.out"
cmp "$tmp/reference.out" "$tmp/actual.out"
printf '[a/b]\n[a/b]\n[/b]\n[/b]\n[/b]\n[b]\n[a]\n[a]\n[/]\n[]\n[/]\n[a/b/c]\n[a/b/..]\n[./b]\n[a/.]\n[/x]\n[a/b/]\n[/a/b]\n[a]\n[]\n[/]\n[a]\n[a]\n[/]\n[/]\n[]\n[a/b]\n[/a]\n[]\n[/]\n[a]\n[b.txt]\n[b]\n[]\n[]\n[b.txt]\n[a]\n[.]\n[..]\n[.txt]\n[]\n[]\n[]\n[]\n[]\n[.gz]\n[.]\n[.b]\n[]\n[.d]\n[.z]\n[]\n[]\n[]\n[b]\n[b]\n[.gitignore]\n[a.tar]\n[a]\n[.a]\n[..]\n[]\n[]\n[c]\n[y]\n[..txt]\n[.a]\n' \
    | cmp - "$tmp/actual.out"
echo "PASS native path_join path_dir path_base path_ext path_stem differential"
# env_get and env_has match the C backend's getenv wrappers: a
# missing name reads as "" and false without trapping, a
# set-but-empty value reads as "" and true, and a value may
# itself contain '='. now_ms is wall-clock epoch milliseconds,
# monotonic_ms never goes backwards, and sleep_ms waits at
# least roughly the requested time (lower bound only, since
# scheduling may overshoot). The clock values themselves cannot
# be pinned, so both binaries must print the same properties.
cat >envtime.ache <<'EOF'
fn main() -> int {
    print("[" + env_get("ACHE_NATIVE_SET") + "]")
    print(env_has("ACHE_NATIVE_SET"))
    print(len(env_get("ACHE_NATIVE_EMPTY")))
    print(env_has("ACHE_NATIVE_EMPTY"))
    print(len(env_get("ACHE_NATIVE_MISSING_XYZ")))
    print(env_has("ACHE_NATIVE_MISSING_XYZ"))
    print("[" + env_get("ACHE_NATIVE_EQ") + "]")
    print(env_has("ACHE_NATIVE"))
    print(env_has("ACHE_NATIVE_SETX"))
    print(len(env_get("")))
    print(env_has(""))
    print(now_ms() > 1700000000000)
    let a = monotonic_ms()
    sleep_ms(30)
    let b = monotonic_ms()
    print(b >= a)
    print(b - a >= 10)
    sleep_ms(0)
    print(now_ms() >= now_ms() - 1000)
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build envtime.ache -o envtime.bin
timeout 30 env -i PATH=/none ACHE_NATIVE_SET=hello ACHE_NATIVE_EMPTY= \
    ACHE_NATIVE_EQ=a=b ./envtime.bin >"$tmp/actual.out"
"$tmp/seed" check envtime.ache >/dev/null
"$tmp/seed" emit-c envtime.ache >"$tmp/envtime.c"
cc -O1 "$tmp/envtime.c" -o "$tmp/envtime.ref"
timeout 30 env -i PATH=/none ACHE_NATIVE_SET=hello ACHE_NATIVE_EMPTY= \
    ACHE_NATIVE_EQ=a=b "$tmp/envtime.ref" >"$tmp/reference.out"
cmp "$tmp/reference.out" "$tmp/actual.out"
printf '[hello]\n1\n0\n1\n0\n0\n[a=b]\n0\n0\n0\n0\n1\n1\n1\n1\n' \
    | cmp - "$tmp/actual.out"
echo "PASS native env_get env_has now_ms monotonic_ms sleep_ms differential"
# A negative sleep traps with the C backend's exact message and
# exit code, before sleeping.
cat >sleepneg.ache <<'EOF'
fn main() -> int {
    sleep_ms(0 - 1)
    print("unreachable")
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build sleepneg.ache -o sleepneg.bin
status=0
timeout 30 env -i PATH=/none ./sleepneg.bin \
    >"$tmp/actual.out" 2>"$tmp/actual.err" || status=$?
[[ $status == 1 && ! -s "$tmp/actual.out" ]]
printf 'sleep_ms: negative duration\n' | cmp - "$tmp/actual.err"
"$tmp/seed" emit-c sleepneg.ache >"$tmp/sleepneg.c"
cc -O1 "$tmp/sleepneg.c" -o "$tmp/sleepneg.ref"
status=0
"$tmp/sleepneg.ref" >"$tmp/reference.out" 2>"$tmp/reference.err" \
    || status=$?
[[ $status == 1 ]]
cmp "$tmp/reference.out" "$tmp/actual.out"
cmp "$tmp/reference.err" "$tmp/actual.err"
echo "PASS native sleep_ms negative duration trap"
# Bitwise/shift compound assignment matches the C backend,
# including field and index targets and the shift trap.
cat >cmpbit.ache <<'EOF'
struct G { s: int }
let mut g = G(29)
fn main() {
    let mut x = 12
    x &= 10
    print(x)
    x |= 3
    print(x)
    x ^= 5
    print(x)
    print(x <<= 2)
    x >>= 3
    print(x)
    let mut y = 0 - 8
    y >>= 2
    print(y)
    g.s &= 12
    print(g.s)
    g.s <<= 1
    print(g.s)
    let mut xs = [10, 23, 30]
    xs[1] &= 12
    print(xs[1])
    xs[0] <<= 2
    print(xs[0])
    xs[2] >>= 2
    print(xs[2])
}
EOF
timeout 30 env -i PATH=/none ./N3 build cmpbit.ache -o cmpbit.bin
timeout 30 env -i PATH=/none ./cmpbit.bin >"$tmp/actual.out"
"$tmp/seed" emit-c cmpbit.ache >"$tmp/cmpbit.c"
cc -O1 "$tmp/cmpbit.c" -o "$tmp/cmpbit.ref"
"$tmp/cmpbit.ref" >"$tmp/reference.out"
cmp "$tmp/reference.out" "$tmp/actual.out"
printf '8\n11\n14\n56\n7\n-2\n12\n24\n4\n40\n7\n' \
    | cmp - "$tmp/actual.out"
cat >cmpbitshift.ache <<'EOF'
fn main() {
    let mut x = 1
    x <<= 64
    print(x)
}
EOF
timeout 30 env -i PATH=/none ./N3 build cmpbitshift.ache -o cmpbitshift.bin
status=0
timeout 30 env -i PATH=/none ./cmpbitshift.bin \
    >"$tmp/actual.out" 2>"$tmp/actual.err" || status=$?
[[ $status == 1 && ! -s "$tmp/actual.out" ]]
"$tmp/seed" emit-c cmpbitshift.ache >"$tmp/cmpbitshift.c"
cc -O1 "$tmp/cmpbitshift.c" -o "$tmp/cmpbitshift.ref"
status=0
"$tmp/cmpbitshift.ref" >"$tmp/reference.out" 2>"$tmp/reference.err" \
    || status=$?
[[ $status == 1 ]]
cmp "$tmp/reference.out" "$tmp/actual.out"
cmp "$tmp/reference.err" "$tmp/actual.err"
echo "PASS native bitwise compound assignment differential"
# Wrong-arity calls reject cleanly (rc 1, no output), as the
# checker rejects them, instead of reading unset registers.
while IFS='|' read -r name src; do
    printf '%s
' "$src" >arity.ache
    seed_reject arity.ache
done <<'EOF'
len|fn main() -> int { print(len()) return 0 }
len|fn main() -> int { print(len("a", "b")) return 0 }
push|fn main() -> int { let mut a = [1] push(a) return 0 }
index_of|fn main() -> int { print(index_of("a")) return 0 }
last_index_of|fn main() -> int { print(last_index_of("a")) return 0 }
count|fn main() -> int { print(count("a", "b", "c")) return 0 }
replace|fn main() -> int { print(replace("a", "b")) return 0 }
lower|fn main() -> int { print(lower("a", "b")) return 0 }
upper|fn main() -> int { print(upper("a", "b")) return 0 }
upper|fn main() -> int { print(upper()) return 0 }
trim|fn main() -> int { print(trim()) return 0 }
trim|fn main() -> int { print(trim("a", "b")) return 0 }
trim_chars|fn main() -> int { print(trim_chars("a")) return 0 }
trim_chars|fn main() -> int { print(trim_chars("a", "b", "c")) return 0 }
is_alpha|fn main() -> int { print(is_alpha()) return 0 }
is_alpha|fn main() -> int { print(is_alpha(65, 66)) return 0 }
is_space|fn main() -> int { print(is_space()) return 0 }
is_space|fn main() -> int { print(is_space(32, 9)) return 0 }
path_join|fn main() -> int { print(path_join("a")) return 0 }
path_join|fn main() -> int { print(path_join("a", "b", "c")) return 0 }
path_dir|fn main() -> int { print(path_dir()) return 0 }
path_dir|fn main() -> int { print(path_dir("a", "b")) return 0 }
path_base|fn main() -> int { print(path_base()) return 0 }
path_base|fn main() -> int { print(path_base("a", "b")) return 0 }
path_ext|fn main() -> int { print(path_ext()) return 0 }
path_ext|fn main() -> int { print(path_ext("a", "b")) return 0 }
path_stem|fn main() -> int { print(path_stem()) return 0 }
path_stem|fn main() -> int { print(path_stem("a", "b")) return 0 }
env_get|fn main() -> int { print(env_get()) return 0 }
env_get|fn main() -> int { print(env_get("a", "b")) return 0 }
env_has|fn main() -> int { print(env_has()) return 0 }
env_has|fn main() -> int { print(env_has("a", "b")) return 0 }
now_ms|fn main() -> int { print(now_ms(1)) return 0 }
monotonic_ms|fn main() -> int { print(monotonic_ms(1)) return 0 }
sleep_ms|fn main() -> int { sleep_ms() return 0 }
sleep_ms|fn main() -> int { sleep_ms(1, 2) return 0 }
split|fn main() -> int { print(len(split(""))) return 0 }
arg_count|fn main() -> int { print(arg_count(1)) return 0 }
print|fn main() -> int { print() return 0 }
exit|fn main() -> int { exit() return 0 }
slice|fn main() -> int { print(slice("abc", 1)) return 0 }
byte_at|fn main() -> int { print(byte_at("a")) return 0 }
contains|fn main() -> int { print(contains("a")) return 0 }
starts_with|fn main() -> int { print(starts_with("a")) return 0 }
ends_with|fn main() -> int { print(ends_with("a", "b", "c")) return 0 }
index_of_from|fn main() -> int { print(index_of_from("a", "b")) return 0 }
repeat|fn main() -> int { print(repeat("a")) return 0 }
pad_left|fn main() -> int { print(pad_left("a", 5)) return 0 }
pad_right|fn main() -> int { print(pad_right("a", 5, "0", "x")) return 0 }
parse_int|fn main() -> int { print(parse_int()) return 0 }
parse_int|fn main() -> int { print(parse_int("1", "2")) return 0 }
str|fn main() -> int { print(str()) return 0 }
chr|fn main() -> int { print(chr(65, 66)) return 0 }
is_digit|fn main() -> int { print(is_digit()) return 0 }
arg|fn main() -> int { print(arg()) return 0 }
read_file|fn main() -> int { print(read_file()) return 0 }
write_bytes|fn main() -> int { print(write_bytes("x")) return 0 }
make_executable|fn main() -> int { print(make_executable()) return 0 }
join|fn main() -> int { print(join(split("", ","))) return 0 }
parse_float|fn main() -> int { print(parse_float()) return 0 }
str_float|fn main() -> int { print(str_float(1.0, 2.0)) return 0 }
eprint|fn main() -> int { eprint() return 0 }
f|fn f(x: int) -> int { return x } fn main() -> int { print(f()) return 0 }
EOF
echo "PASS native arity rejections"
# Wrong-kind string arguments reject cleanly too, in every
# position, instead of reaching the runtime as raw pointers.
while IFS='|' read -r name src; do
    printf '%s
' "$src" >kind.ache
    seed_reject kind.ache
done <<'KIND_EOF'
index_of|fn main() -> int { print(index_of("hello", 65)) return 0 }
index_of|fn main() -> int { print(index_of("hello", true)) return 0 }
contains|fn main() -> int { print(contains("hello", 65)) return 0 }
contains|fn main() -> int { print(contains([1, 2], "a")) return 0 }
index_of|fn main() -> int { print(index_of(["a"], 65)) return 0 }
last_index_of|fn main() -> int { print(last_index_of(65, "a")) return 0 }
count|fn main() -> int { print(count([1, 2], true)) return 0 }
replace|fn main() -> int { print(replace("aaa", 65, "b")) return 0 }
replace|fn main() -> int { print(replace("aaa", "a", 66)) return 0 }
upper|fn main() -> int { print(upper(65)) return 0 }
upper|fn main() -> int { print(upper(true)) return 0 }
trim|fn main() -> int { print(trim(65)) return 0 }
trim_chars|fn main() -> int { print(trim_chars(65, "a")) return 0 }
trim_chars|fn main() -> int { print(trim_chars("aaa", 65)) return 0 }
is_alpha|fn main() -> int { print(is_alpha("a")) return 0 }
is_alpha|fn main() -> int { print(is_alpha(true)) return 0 }
is_space|fn main() -> int { print(is_space(" ")) return 0 }
is_space|fn main() -> int { print(is_space(1.5)) return 0 }
starts_with|fn main() -> int { print(starts_with(65, "a")) return 0 }
starts_with|fn main() -> int { print(starts_with("a", true)) return 0 }
ends_with|fn main() -> int { print(ends_with("a", 65)) return 0 }
index_of_from|fn main() -> int { print(index_of_from(65, "b", 0)) return 0 }
index_of_from|fn main() -> int { print(index_of_from("a", "b", "0")) return 0 }
repeat|fn main() -> int { print(repeat(65, 2)) return 0 }
repeat|fn main() -> int { print(repeat("a", "b")) return 0 }
pad_left|fn main() -> int { print(pad_left("a", "5", "0")) return 0 }
pad_left|fn main() -> int { print(pad_left("a", 5, 65)) return 0 }
pad_right|fn main() -> int { print(pad_right(65, 5, "0")) return 0 }
parse_int|fn main() -> int { print(parse_int(65)) return 0 }
parse_int|fn main() -> int { print(parse_int(true)) return 0 }
path_join|fn main() -> int { print(path_join(65, "b")) return 0 }
path_join|fn main() -> int { print(path_join("a", 65)) return 0 }
path_join|fn main() -> int { print(path_join(true, "b")) return 0 }
path_dir|fn main() -> int { print(path_dir(65)) return 0 }
path_base|fn main() -> int { print(path_base(65)) return 0 }
path_ext|fn main() -> int { print(path_ext(true)) return 0 }
path_stem|fn main() -> int { print(path_stem(1.5)) return 0 }
env_get|fn main() -> int { print(env_get(65)) return 0 }
env_get|fn main() -> int { print(env_get(true)) return 0 }
env_has|fn main() -> int { print(env_has(65)) return 0 }
sleep_ms|fn main() -> int { sleep_ms("x") return 0 }
sleep_ms|fn main() -> int { sleep_ms(1.5) return 0 }
KIND_EOF
echo "PASS native string kind rejections"
# sleep_ms returns void, so using its value rejects cleanly
# instead of reading whatever the runtime left in rax.
printf '%s\n' 'fn main() -> int { print(sleep_ms(0)) return 0 }' \
    >voidsleep.ache
seed_reject voidsleep.ache
echo "PASS native sleep_ms void rejection"
# Maps: the example must match its expected output, and each probe
# below must match the seed C backend byte for byte (stdout, stderr
# and exit status). len(map) is not in the language -- the checker
# rejects it -- so map_len is the only length probe and len(map)
# is a rejection case below. Maps have no type annotation either,
# so passing or returning one is likewise a rejection case.
timeout 30 env -i PATH=/none ./N3 build maps.ache -o maps.bin
timeout 30 env -i PATH=/none ./maps.bin >"$tmp/actual.out" 2>"$tmp/actual.err"
cmp "$tmp/actual.out" "$root/tests/maps.expected"
[[ ! -s "$tmp/actual.err" ]]
echo "PASS native maps example"
run_probe() {
    local name=$1
    local want=${2:-0}
    timeout 30 env -i PATH=/none ./N3 build "$name.ache" -o "$name.bin"
    "$tmp/seed" emit-c "$name.ache" >"$name.c"
    cc -O1 "$name.c" -o "$name.ref"
    probe_status=0
    timeout 30 env -i PATH=/none "./$name.bin" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || probe_status=$?
    probe_ref_status=0
    timeout 30 env -i PATH=/none "./$name.ref" \
        >"$tmp/reference.out" 2>"$tmp/reference.err" || probe_ref_status=$?
    [[ $probe_status == "$want" && $probe_ref_status == "$want" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
}
# Insert, overwrite, get, has hit/miss, map_len, two independent
# maps, a let mut alias sharing its map, and a global map mutated
# in a function.
cat >mapbasic.ache <<'EOF'
let mut g = map_new()
fn bump(key: string) {
    if map_has(g, key) { map_set(g, key, map_get(g, key) + 1) } else { map_set(g, key, 1) }
}
fn main() {
    let mut m = map_new()
    print(map_len(m))
    print(map_has(m, "a"))
    map_set(m, "a", 1)
    map_set(m, "b", 2)
    map_set(m, "a", 10)
    print(map_get(m, "a"))
    print(map_get(m, "b"))
    print(map_has(m, "a"))
    print(map_has(m, "c"))
    print(map_len(m))
    map_set(m, "b", 2)
    print(map_len(m))
    map_set(m, "c", map_get(m, "a") + map_get(m, "b"))
    map_set(m, "c", map_get(m, "c") + 1)
    print(map_get(m, "c"))
    let mut other = map_new()
    map_set(other, "a", 100)
    print(map_get(m, "a") + map_get(other, "a"))
    let mut alias = m
    map_set(alias, "d", 4)
    print(map_get(m, "d"))
    print(map_len(m))
    map_set(m, "e", 5)
    print(map_get(alias, "e"))
    print(map_len(alias))
    bump("x")
    bump("x")
    bump("y")
    print(map_get(g, "x"))
    print(map_get(g, "y"))
    print(map_len(g))
    m = map_new()
    print(map_len(m))
    print(map_has(m, "a"))
    print(map_get(alias, "d"))
    print(map_len(alias))
}
EOF
run_probe mapbasic
# map_keys is sorted by unsigned byte, so chr(128) and chr(255)
# come after "z"; also covers an empty map and the empty-string key.
cat >mapkeys.ache <<'EOF'
fn main() {
    let mut empty = map_new()
    let none = map_keys(empty)
    print(len(none))
    let mut m = map_new()
    map_set(m, "banana", 3)
    map_set(m, "Apple", 1)
    map_set(m, "apple", 2)
    map_set(m, "10", 10)
    map_set(m, "2", 20)
    map_set(m, "", 0)
    map_set(m, "a", 4)
    map_set(m, "aa", 5)
    map_set(m, "aA", 6)
    map_set(m, "_x", 7)
    map_set(m, "Z", 8)
    map_set(m, "z", 26)
    map_set(m, chr(127), 127)
    map_set(m, chr(128), 128)
    map_set(m, chr(255), 255)
    map_set(m, "banana", 30)
    let ks = map_keys(m)
    print(len(ks))
    print(map_len(m))
    for i in 0..len(ks) {
        print(ks[i])
        print(map_get(m, ks[i]))
    }
    print(byte_at(ks[len(ks) - 4], 0))
    print(byte_at(ks[len(ks) - 3], 0))
    print(byte_at(ks[len(ks) - 2], 0))
    print(byte_at(ks[len(ks) - 1], 0))
}
EOF
run_probe mapkeys
# Hash seeds may differ between runs; sorted output must not.
timeout 30 env -i PATH=/none ./mapkeys.bin \
    >"$tmp/keys-again.out" 2>"$tmp/keys-again.err"
cmp "$tmp/actual.out" "$tmp/keys-again.out"
[[ ! -s "$tmp/keys-again.err" ]]
# Growth thresholds at 12, 23 and 45 distinct keys (checked just
# before, at and just after each, with every key read back), then
# growth and rehashing at 10000 keys, overwrite after growth, and
# collision stress: shared prefixes, shared suffixes, long keys.
cat >mapgrow.ache <<'EOF'
fn main() {
    let mut b = map_new()
    let mut i = 0
    let mut sum = 0
    let mut j = 0
    while i < 46 {
        map_set(b, "b" + str(i), i * 7)
        i += 1
        if i == 11 || i == 12 || i == 13 || i == 22 || i == 23 ||
           i == 24 || i == 44 || i == 45 || i == 46 {
            map_set(b, "b0", 0)
            print(map_len(b))
            sum = 0
            j = 0
            while j < i {
                sum += map_get(b, "b" + str(j))
                j += 1
            }
            print(sum)
            print(map_has(b, "b" + str(i)))
        }
    }
    map_set(b, "b11", -11)
    map_set(b, "b22", -22)
    map_set(b, "b44", -44)
    print(map_len(b))
    print(map_get(b, "b11"))
    print(map_get(b, "b22"))
    print(map_get(b, "b44"))
    print(map_get(b, "b45"))
    let mut m = map_new()
    i = 0
    while i < 10000 {
        map_set(m, "k" + str(i), i)
        i += 1
    }
    print(map_len(m))
    sum = 0
    i = 0
    while i < 10000 {
        sum += map_get(m, "k" + str(i))
        i += 1
    }
    print(sum)
    i = 0
    while i < 10000 {
        map_set(m, "k" + str(i), -i)
        i += 1000
    }
    print(map_len(m))
    print(map_get(m, "k0"))
    print(map_get(m, "k9000"))
    print(map_get(m, "k9999"))
    print(map_has(m, "k10000"))
    let mut c = map_new()
    i = 0
    while i < 2000 {
        map_set(c, "shared-prefix-" + str(i) + "-shared-suffix", i)
        map_set(c, str(i) + "-shared-suffix", 1000000 + i)
        i += 1
    }
    let mut big = ""
    i = 0
    while i < 50 {
        big += "abcdefghij"
        i += 1
    }
    map_set(c, big, 1)
    map_set(c, big + "x", 2)
    map_set(c, "x" + big, 3)
    print(map_len(c))
    sum = 0
    i = 0
    while i < 2000 {
        sum += map_get(c, "shared-prefix-" + str(i) + "-shared-suffix")
        sum += map_get(c, str(i) + "-shared-suffix")
        i += 1
    }
    print(sum)
    print(len(big))
    print(map_get(c, big))
    print(map_get(c, big + "x"))
    print(map_get(c, "x" + big))
    print(map_has(c, big + "y"))
}
EOF
run_probe mapgrow
# Empty-string key and the full int64 value range.
cat >mapvalues.ache <<'EOF'
fn main() {
    let mut m = map_new()
    map_set(m, "", 0)
    map_set(m, "neg", -42)
    map_set(m, "max", 9223372036854775807)
    map_set(m, "min", -9223372036854775807 - 1)
    print(map_get(m, ""))
    print(map_get(m, "neg"))
    print(map_get(m, "max"))
    print(map_get(m, "min"))
    print(map_has(m, ""))
    print(map_len(m))
    map_set(m, "", -1)
    print(map_get(m, ""))
    print(map_len(m))
}
EOF
run_probe mapvalues
echo "PASS native map probes against C reference"
# A map_get miss exits 1 with exactly this stderr, and stdout
# written before the miss is preserved.
cat >mapmiss.ache <<'EOF'
fn main() {
    let mut m = map_new()
    map_set(m, "here", 1)
    print(map_get(m, "here"))
    print("before")
    print(map_get(m, "nope"))
    print("after")
}
EOF
run_probe mapmiss 1
[[ $probe_status == 1 ]]
printf '1\nbefore\n' | cmp - "$tmp/actual.out"
printf 'key not found: nope\n' | cmp - "$tmp/actual.err"
echo "PASS native map_get miss"
# Unsupported map shapes must reject at compile time: rc 1, no
# output file, and the seed checker's diagnostic byte for byte:
# the grafted checker decides legality before lowering.
# That includes len(map) and map_set used as a value: map_set is
# void, statement position only.
map_reject() {
    seed_reject "$1.ache"
}
cat >rej-arity.ache <<'EOF'
fn main() {
    let mut m = map_new()
    map_set(m, "a")
}
EOF
cat >rej-get-int.ache <<'EOF'
fn main() {
    print(map_get(3, "a"))
}
EOF
cat >rej-set-string.ache <<'EOF'
fn main() {
    let mut m = map_new()
    map_set(m, "a", "hi")
}
EOF
cat >rej-set-key-int.ache <<'EOF'
fn main() {
    let mut m = map_new()
    map_set(m, 1, 2)
}
EOF
cat >rej-len-map.ache <<'EOF'
fn main() {
    let mut m = map_new()
    map_set(m, "a", 1)
    print(len(m))
}
EOF
cat >rej-set-print.ache <<'EOF'
fn main() {
    let mut m = map_new()
    print(map_set(m, "a", 1))
}
EOF
cat >rej-set-let.ache <<'EOF'
fn main() {
    let mut m = map_new()
    let x = map_set(m, "a", 1)
    print(x)
}
EOF
cat >rej-print.ache <<'EOF'
fn main() {
    let mut m = map_new()
    print(m)
}
EOF
cat >rej-arith.ache <<'EOF'
fn main() {
    let mut m = map_new()
    print(m + 1)
}
EOF
cat >rej-compare.ache <<'EOF'
fn main() {
    let mut m = map_new()
    let mut n = map_new()
    print(m == n)
}
EOF
cat >rej-index.ache <<'EOF'
fn main() {
    let mut m = map_new()
    print(m[0])
}
EOF
cat >rej-for.ache <<'EOF'
fn main() {
    let mut m = map_new()
    for x in m {
        print(x)
    }
}
EOF
cat >rej-array.ache <<'EOF'
fn main() {
    let a = [map_new()]
    print(len(a))
}
EOF
cat >rej-pass.ache <<'EOF'
fn add(m: map) {
    map_set(m, "x", 9)
}
fn main() {
    let mut m = map_new()
    add(m)
    print(map_get(m, "x"))
}
EOF
cat >rej-return.ache <<'EOF'
fn mk() {
    let mut m = map_new()
    map_set(m, "x", 7)
    return m
}
fn main() {
    let m = mk()
    print(map_len(m))
}
EOF
cat >rej-reserved.ache <<'EOF'
fn map_new() -> int {
    return 7
}
fn main() {
    print(map_new())
}
EOF
cat >rej-immutable.ache <<'EOF'
fn main() {
    let m = map_new()
    map_set(m, "a", 1)
    print(map_len(m))
}
EOF
cat >rej-temp.ache <<'EOF'
fn main() {
    map_set(map_new(), "a", 1)
    print(1)
}
EOF
cat >rej-duplicate.ache <<'EOF'
let mut m = map_new()
let mut m = map_new()
fn main() {
    print(map_len(m))
}
EOF
for name in rej-arity rej-get-int rej-set-string rej-set-key-int \
            rej-len-map rej-set-print rej-set-let rej-print \
            rej-arith rej-compare rej-index rej-for rej-array \
            rej-pass rej-return rej-reserved rej-immutable \
            rej-temp rej-duplicate; do
    map_reject "$name"
done
echo "PASS native map rejections"
# Structs: the example must match its expected output, and each
# probe below must match the seed C backend byte for byte (stdout,
# stderr and exit status).
timeout 30 env -i PATH=/none ./N3 build structs.ache -o structs.bin
timeout 30 env -i PATH=/none ./structs.bin >"$tmp/actual.out" 2>"$tmp/actual.err"
cmp "$tmp/actual.out" "$root/tests/structs.expected"
[[ ! -s "$tmp/actual.err" ]]
echo "PASS native structs example"
# Globals mixing a struct value with maps and arrays.
timeout 30 env -i PATH=/none ./N3 build globals.ache -o globals.bin
timeout 30 env -i PATH=/none ./globals.bin >"$tmp/actual.out" 2>"$tmp/actual.err"
cmp "$tmp/actual.out" "$root/tests/globals.expected"
[[ ! -s "$tmp/actual.err" ]]
echo "PASS native globals example"
struct_probe() {
    local name=$1
    timeout 30 env -i PATH=/none ./N3 build "$name.ache" -o "$name.bin"
    "$tmp/seed" emit-c "$name.ache" >"$name.c"
    cc -O1 "$name.c" -o "$name.ref"
    probe_status=0
    timeout 30 env -i PATH=/none "./$name.bin" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || probe_status=$?
    probe_ref_status=0
    timeout 30 env -i PATH=/none "./$name.ref" \
        >"$tmp/reference.out" 2>"$tmp/reference.err" || probe_ref_status=$?
    [[ $probe_status == "$probe_ref_status" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
}
# Nested structs three deep, field write chains through
# b.inner.x and w.outer.inner.x (plain and compound), and a
# nested copy that later writes do not reach back into.
cat >structnested.ache <<'EOF'
struct Inner {
    x: int,
    y: int
}
struct Outer {
    inner: Inner,
    tag: int
}
struct Wrap {
    outer: Outer
}
fn main() {
    let mut b = Outer(Inner(1, 2), 7)
    print(b.inner.x)
    print(b.inner.y)
    print(b.tag)
    b.inner.x = 10
    b.inner.y += 20
    print(b.inner.x + b.inner.y)
    let mut w = Wrap(b)
    w.outer.inner.x = 99
    w.outer.tag = 8
    print(b.inner.x)
    print(b.tag)
    print(w.outer.inner.x)
    print(w.outer.tag)
    b = Outer(Inner(3, 4), 9)
    print(b.inner.x * 10 + b.inner.y)
    print(b.tag)
    print(w.outer.inner.y)
}
EOF
struct_probe structnested
# String and bool fields: read, write, compound write,
# concatenation, comparison, len, a bool field as an if
# condition, and same-named fields of different types on
# different structs (field type comes from the owner).
cat >structfields.ache <<'EOF'
struct User {
    name: string,
    age: int,
    active: bool
}
struct Flag {
    on: bool,
    label: string
}
struct ByInt {
    v: int
}
struct ByString {
    v: string
}
fn greet(u: User) -> string {
    return u.name + "!"
}
fn main() {
    let mut u = User("Ada", 36, true)
    print(u.name)
    print(u.age)
    print(u.active)
    u.name = u.name + " Lovelace"
    u.age += 1
    u.active = false
    print(u.name)
    print(u.age)
    print(u.active)
    print(greet(u))
    if u.active { print("on") } else { print("off") }
    print(u.name == "Ada Lovelace")
    print(len(u.name))
    let f = Flag(true, "ready")
    print(f.on)
    print(f.label)
    let a = ByInt(5)
    let b = ByString("five")
    print(a.v + 1)
    print(b.v)
}
EOF
struct_probe structfields
# Copy semantics: let, assignment, parameter and return all
# copy, so writes through the copy never reach the source.
# Includes an immutable global (the globals.ache origin
# shape), a mutable global written in main and in a function,
# and a copy taken from that global.
cat >structcopy.ache <<'EOF'
struct Point {
    x: int,
    y: int
}
let origin = Point(3, 4)
let mut home = Point(1, 1)
fn poke(p: Point) {
    let mut q = p
    q.x = 99
    print(q.x)
}
fn move(p: Point, dx: int) -> Point {
    let mut q = p
    q.x += dx
    return q
}
fn set_home() {
    home.y = 8
}
fn main() {
    print(origin.x + origin.y)
    let a = origin
    let mut b = a
    b.x = 30
    print(a.x)
    print(b.x)
    print(origin.x)
    let mut c = Point(0, 0)
    c = b
    c.y = 44
    print(b.y)
    print(c.y)
    poke(b)
    print(b.x)
    let d = move(b, 5)
    print(b.x)
    print(d.x)
    print(d.y)
    home.x = 9
    set_home()
    print(home.x)
    print(home.y)
    let mut e = home
    e.x = 100
    print(home.x)
    print(e.x)
}
EOF
struct_probe structcopy
# A struct returned from a function and immediately field-read,
# including a nested field, two calls in one expression whose
# results must not clobber each other, and a call nested in
# another call's argument.
cat >structreturn.ache <<'EOF'
struct Inner {
    x: int
}
struct Outer {
    inner: Inner,
    tag: int
}
fn mk(x: int) -> Outer {
    return Outer(Inner(x), x + 1)
}
fn main() {
    print(mk(5).inner.x)
    print(mk(5).tag)
    print(mk(1).inner.x + mk(2).inner.x)
    print(mk(1).tag + mk(2).tag)
    let o = mk(7)
    print(o.inner.x)
    print(o.tag)
    print(mk(mk(3).inner.x).tag)
    if mk(0).inner.x == 0 { print("zero") } else { print("nonzero") }
    let mut p = mk(10)
    p.inner.x += mk(1).inner.x
    print(p.inner.x)
}
EOF
struct_probe structreturn
# Structs created and mutated inside if, while and for bodies
# (range and array iteration), with an outer struct updated
# from each iteration.
cat >structflow.ache <<'EOF'
struct Point {
    x: int,
    y: int
}
fn main() {
    let mut p = Point(0, 0)
    if p.x == 0 {
        p.x = 1
        let q = Point(2, 3)
        print(q.x + q.y)
    } else {
        p.x = 9
        let q = Point(4, 5)
        print(q.x + q.y)
    }
    print(p.x)
    let mut i = 0
    while i < 3 {
        let mut r = Point(i, i * 10)
        r.y += 1
        print(r.x)
        print(r.y)
        p.y += r.y
        i += 1
    }
    print(p.y)
    for j in 0..3 {
        let s = Point(j, j * j)
        print(s.x + s.y)
    }
    for j in [10, 20, 30] {
        let t = Point(j, 1)
        p.x += t.x
    }
    print(p.x)
    if p.y > 30 {
        let mut u = Point(p.x, p.y)
        u.x = 0
        print(u.y)
    }
    print(p.x)
}
EOF
struct_probe structflow
# Shadowing: a parameter and nested lets shadow a global and
# each other, an inner struct shadows an int and a struct of
# another type, and the outer binding is intact afterwards.
cat >structshadow.ache <<'EOF'
struct Point {
    x: int,
    y: int
}
struct Named {
    name: string
}
let p = Point(1, 2)
fn show(p: Point) -> int {
    return p.x
}
fn main() {
    print(p.x)
    let p = Point(3, 4)
    print(p.x)
    if true {
        let p = Point(5, 6)
        print(p.x)
        if true {
            let mut p = Point(7, 8)
            p.x = 70
            print(p.x)
        }
        print(p.x)
        let p2 = Named("inner")
        print(p2.name)
    }
    print(p.x)
    print(p.y)
    print(show(Point(9, 10)))
    print(p.x)
    let n = 1
    if true {
        let n = Point(11, 12)
        print(n.x + n.y)
    }
    print(n)
    if true {
        let p = Named("shadowed")
        print(p.name)
    }
    print(p.x)
}
EOF
struct_probe structshadow
echo "PASS native struct probes against C reference"
# Unsupported struct shapes must reject at compile time: rc 1, no
# output file, and the seed checker's diagnostic byte for byte:
# the grafted checker decides legality before lowering.
# Every case here is already rejected by the checker -- unknown
# field, wrong
# construction arity or field kind, print(struct), struct ==
# struct, writing through an immutable binding, and an array of
# structs (array elements are int or string only).
struct_reject() {
    seed_reject "$1.ache"
}
cat >srej-unknown-field.ache <<'EOF'
struct Point {
    x: int,
    y: int
}
fn main() {
    let p = Point(1, 2)
    print(p.zzz)
}
EOF
cat >srej-arity-few.ache <<'EOF'
struct Point {
    x: int,
    y: int
}
fn main() {
    let p = Point(1)
    print(p.x)
}
EOF
cat >srej-arity-many.ache <<'EOF'
struct Point {
    x: int,
    y: int
}
fn main() {
    let p = Point(1, 2, 3)
    print(p.x)
}
EOF
cat >srej-kind.ache <<'EOF'
struct Point {
    x: int,
    y: int
}
fn main() {
    let p = Point("s", 2)
    print(p.x)
}
EOF
cat >srej-kind-nested.ache <<'EOF'
struct Inner {
    x: int
}
struct Outer {
    inner: Inner
}
fn main() {
    let o = Outer(1)
    print(o.inner.x)
}
EOF
cat >srej-print.ache <<'EOF'
struct Point {
    x: int,
    y: int
}
fn main() {
    let p = Point(1, 2)
    print(p)
}
EOF
cat >srej-compare.ache <<'EOF'
struct Point {
    x: int,
    y: int
}
fn main() {
    let p = Point(1, 2)
    let q = Point(1, 2)
    print(p == q)
}
EOF
cat >srej-immutable.ache <<'EOF'
struct Point {
    x: int,
    y: int
}
fn main() {
    let p = Point(1, 2)
    p.x = 3
    print(p.x)
}
EOF
cat >srej-immutable-nested.ache <<'EOF'
struct Inner {
    x: int
}
struct Outer {
    inner: Inner
}
fn main() {
    let o = Outer(Inner(1))
    o.inner.x = 2
    print(o.inner.x)
}
EOF
cat >srej-array.ache <<'EOF'
struct Point {
    x: int,
    y: int
}
fn main() {
    let a = [Point(1, 2), Point(3, 4)]
    print(a[0].x)
    print(a[1].y)
}
EOF
for name in srej-unknown-field srej-arity-few \
            srej-arity-many srej-kind srej-kind-nested \
            srej-print srej-compare srej-immutable \
            srej-immutable-nested srej-array; do
    struct_reject "$name"
done
echo "PASS native struct rejections"
# Enums and match: the int-match example must match its expected
# output, and each probe below must match the seed C backend byte
# for byte (stdout, stderr and exit status). Enum payloads are
# int, float, bool or string, as in the checker; struct/enum
# payloads are checker rejections, covered below. The enums and
# types examples declare float payloads and compile whole now.
timeout 30 env -i PATH=/none ./N3 build match.ache -o match.bin
timeout 30 env -i PATH=/none ./match.bin >"$tmp/actual.out" 2>"$tmp/actual.err"
cmp "$tmp/actual.out" "$root/tests/match.expected"
[[ ! -s "$tmp/actual.err" ]]
echo "PASS native match example"
for name in enums types; do
    timeout 30 env -i PATH=/none ./N3 build "$name.ache" -o "$name.bin"
    timeout 30 env -i PATH=/none "./$name.bin" >"$tmp/actual.out" 2>"$tmp/actual.err"
    cmp "$tmp/actual.out" "$root/tests/$name.expected"
    [[ ! -s "$tmp/actual.err" ]]
done
echo "PASS native enums and types examples"
enum_probe() {
    local name=$1
    timeout 30 env -i PATH=/none ./N3 build "$name.ache" -o "$name.bin"
    "$tmp/seed" emit-c "$name.ache" >"$name.c"
    cc -O1 "$name.c" -o "$name.ref"
    probe_status=0
    timeout 30 env -i PATH=/none "./$name.bin" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || probe_status=$?
    probe_ref_status=0
    timeout 30 env -i PATH=/none "./$name.ref" \
        >"$tmp/reference.out" 2>"$tmp/reference.err" || probe_ref_status=$?
    [[ $probe_status == "$probe_ref_status" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
}
# Int, string and bool payloads plus a no-payload variant:
# match binding, (_) to ignore a payload, a wildcard arm, a
# binder shadowing a local, and the same binder name reused
# across arms with different payload types.
cat >enumbasic.ache <<'EOF'
enum Msg {
    Num(int),
    Name(string),
    Flag(bool),
    Empty
}
fn describe(m: Msg) -> string {
    return match m {
        Msg.Num(n) => "num",
        Msg.Name(s) => s,
        Msg.Flag(b) => "flag",
        Msg.Empty => "empty"
    }
}
fn main() {
    print(describe(Msg.Num(42)))
    print(describe(Msg.Name("hi")))
    print(describe(Msg.Flag(true)))
    print(describe(Msg.Empty))
    let m = Msg.Num(-7)
    print(match m {
        Msg.Num(n) => n * 2,
        _ => 0
    })
    print(match Msg.Name("x") {
        Msg.Name(_) => 1,
        _ => 2
    })
    print(match Msg.Flag(true) {
        Msg.Flag(b) => b,
        _ => false
    })
    print(match Msg.Flag(false) {
        Msg.Flag(b) => b,
        _ => true
    })
    print(match Msg.Name("hello") {
        Msg.Name(s) => len(s),
        _ => 0
    })
    print(match Msg.Name("ab") {
        Msg.Name(s) => s + s,
        _ => "none"
    })
    let n = 100
    print(match Msg.Num(5) {
        Msg.Num(n) => n,
        _ => 0
    })
    print(n)
    print(match Msg.Empty {
        Msg.Num(n) => n,
        Msg.Name(n) => len(n),
        _ => 7
    })
}
EOF
enum_probe enumbasic
# == and !=: same variant with equal and unequal payloads,
# different variants, no-payload against payload, string
# payloads compared by value ("a" + "b" against "ab"), bool
# payloads, and equality through copies and reassignment.
cat >enumeq.ache <<'EOF'
enum Msg {
    Num(int),
    Name(string),
    Flag(bool),
    Empty
}
fn main() {
    print(Msg.Num(2) == Msg.Num(2))
    print(Msg.Num(2) == Msg.Num(3))
    print(Msg.Num(2) != Msg.Num(3))
    print(Msg.Num(2) == Msg.Empty)
    print(Msg.Empty == Msg.Empty)
    print(Msg.Empty != Msg.Num(0))
    print(Msg.Name("ab") == Msg.Name("a" + "b"))
    print(Msg.Name("ab") == Msg.Name("ac"))
    print(Msg.Name("") == Msg.Name(""))
    print(Msg.Flag(true) == Msg.Flag(true))
    print(Msg.Flag(true) == Msg.Flag(false))
    print(Msg.Flag(true) != Msg.Flag(false))
    let mut a = Msg.Name("first")
    let mut b = a
    print(a == b)
    b = Msg.Name("second")
    print(a == b)
    print(a != b)
    b = a
    print(a == b)
}
EOF
enum_probe enumeq
# Enum parameter, return and globals; match returning a
# string, a struct and an enum; a nested match; a match as
# another match's scrutinee; the scrutinee evaluated exactly
# once (calls stays 1); variant names scoped per enum
# (Shape.Circle against Color.Circle); and a state machine
# reassigning an enum in a loop.
cat >enumflow.ache <<'EOF'
struct Pt {
    x: int,
    y: int
}
enum Shape {
    Circle(int),
    Square(int),
    Point
}
enum Color {
    Circle(string),
    Square
}
let mut current = Shape.Point
let mut label = Color.Square
fn bump(s: Shape) -> Shape {
    return match s {
        Shape.Circle(r) => Shape.Circle(r + 1),
        Shape.Square(side) => Shape.Square(side + 1),
        Shape.Point => Shape.Circle(1)
    }
}
fn to_pt(s: Shape) -> Pt {
    return match s {
        Shape.Circle(r) => Pt(r, r),
        Shape.Square(side) => Pt(side, 0),
        Shape.Point => Pt(0, 0)
    }
}
fn area2(s: Shape) -> int {
    return match s {
        Shape.Circle(r) => match r {
            0 => 0,
            1 => 3,
            _ => 3 * r * r
        },
        Shape.Square(side) => side * side,
        Shape.Point => 0
    }
}
let mut calls = 0
fn next_shape() -> Shape {
    calls += 1
    return Shape.Square(5)
}
fn pick(flag: bool) -> Shape {
    if flag { return Shape.Circle(2) }
    return Shape.Point
}
fn main() {
    print(area2(Shape.Circle(0)))
    print(area2(Shape.Circle(1)))
    print(area2(Shape.Circle(2)))
    print(area2(Shape.Square(3)))
    print(area2(Shape.Point))
    current = bump(current)
    print(area2(current))
    current = bump(current)
    print(area2(current))
    let p = to_pt(Shape.Circle(4))
    print(p.x)
    print(p.y)
    let q = to_pt(Shape.Point)
    print(q.x + q.y)
    print(match next_shape() {
        Shape.Circle(r) => r,
        Shape.Square(side) => side,
        Shape.Point => 0
    })
    print(calls)
    print(area2(pick(true)))
    print(area2(pick(false)))
    print(match match Shape.Circle(3) {
        Shape.Circle(r) => Shape.Square(r),
        _ => Shape.Point
    } {
        Shape.Circle(r) => r,
        Shape.Square(side) => side * 10,
        Shape.Point => 0
    })
    label = Color.Circle("red")
    print(match label {
        Color.Circle(name) => name,
        Color.Square => "none"
    })
    print(match Color.Square {
        Color.Circle(name) => name,
        Color.Square => "none"
    })
    let mut state = Color.Circle("start")
    let mut i = 0
    while i < 3 {
        state = match state {
            Color.Circle(s) => Color.Circle(s + "!"),
            Color.Square => Color.Circle("restart")
        }
        i += 1
    }
    print(match state {
        Color.Circle(s) => s,
        Color.Square => "none"
    })
}
EOF
enum_probe enumflow
# Literal match: int (including a negative pattern and the
# int64 maximum), string (including the empty string and a
# dynamically built scrutinee evaluated once), and bool,
# exhaustive with true/false arms and no wildcard.
cat >matchlit.ache <<'EOF'
let mut calls = 0
fn word() -> string {
    calls += 1
    return "a" + "b"
}
fn grade(score: int) -> string {
    return match score {
        100 => "perfect",
        0 => "zero",
        _ => "somewhere in between"
    }
}
fn main() {
    print(grade(100))
    print(grade(0))
    print(grade(55))
    print(match -5 {
        -5 => 1,
        0 => 2,
        _ => 3
    })
    print(match 9223372036854775807 {
        9223372036854775807 => 1,
        _ => 2
    })
    print(match "ab" {
        "a" => 1,
        "ab" => 2,
        _ => 3
    })
    print(match word() {
        "ab" => 2,
        _ => 3
    })
    print(calls)
    print(match "" {
        "" => 1,
        _ => 2
    })
    print(match true {
        true => 10,
        false => 20
    })
    print(match false {
        true => 10,
        false => 20
    })
    print(match 1 < 2 {
        true => "yes",
        false => "no"
    })
}
EOF
enum_probe matchlit
# A single-variant enum matched exhaustively without a
# wildcard, a wildcard-only match, ten variants matched by
# tag, and int64 extreme payloads.
cat >enumtags.ache <<'EOF'
enum Only {
    One(int)
}
enum Big {
    V0, V1, V2, V3, V4, V5, V6, V7, V8, V9(int)
}
fn tag(b: Big) -> int {
    return match b {
        Big.V0 => 0,
        Big.V1 => 1,
        Big.V2 => 2,
        Big.V3 => 3,
        Big.V4 => 4,
        Big.V5 => 5,
        Big.V6 => 6,
        Big.V7 => 7,
        Big.V8 => 8,
        Big.V9(n) => n
    }
}
fn main() {
    print(match Only.One(5) {
        Only.One(n) => n
    })
    print(match Only.One(5) {
        _ => 9
    })
    print(tag(Big.V0))
    print(tag(Big.V1))
    print(tag(Big.V7))
    print(tag(Big.V8))
    print(tag(Big.V9(9223372036854775807)))
    print(tag(Big.V9(-9223372036854775807 - 1)))
    print(Big.V3 == Big.V3)
    print(Big.V3 == Big.V4)
    print(Big.V9(1) == Big.V9(1))
}
EOF
enum_probe enumtags
# Copy semantics. A struct payload is not in the language
# (the checker rejects it; see the rejections below), and a
# match binder is immutable, so a payload field cannot be
# mutated through a binder. What can be probed: reassigning
# a copied enum leaves the original alone, mutating a struct
# returned by a match, and mutating the enum field of a
# copied struct leaves the original struct's field alone.
cat >enumcopy.ache <<'EOF'
struct Pt {
    x: int,
    y: int
}
enum E {
    Num(int),
    Name(string),
    Empty
}
struct Box {
    v: E,
    n: int
}
fn main() {
    let mut a = E.Name("first")
    let mut b = a
    b = E.Name("second")
    print(match a {
        E.Name(s) => s,
        _ => "other"
    })
    print(match b {
        E.Name(s) => s,
        _ => "other"
    })
    let mut e = E.Num(7)
    let mut f = e
    f = E.Num(8)
    print(match e {
        E.Num(n) => n,
        _ => 0
    })
    print(match f {
        E.Num(n) => n,
        _ => 0
    })
    let mut p = Pt(1, 2)
    let mut q = p
    q.x = 99
    print(p.x)
    print(q.x)
    let mut r = match E.Num(3) {
        E.Num(n) => Pt(n, n * 2),
        E.Name(s) => Pt(len(s), 0),
        E.Empty => Pt(0, 0)
    }
    r.x = 99
    print(r.x)
    print(r.y)
    print(match E.Num(3) {
        E.Num(n) => n,
        _ => 0
    })
    let mut box = Box(E.Num(4), 1)
    print(match box.v {
        E.Num(n) => n + box.n,
        _ => 0
    })
    let mut dup = box
    dup.v = E.Num(9)
    dup.n = 2
    print(match box.v {
        E.Num(n) => n,
        _ => 0
    })
    print(box.n)
    print(match dup.v {
        E.Num(n) => n,
        _ => 0
    })
    print(dup.n)
}
EOF
enum_probe enumcopy
# An enum may take a builtin name: len("hi") stays the builtin
# while len.A(3) constructs. A local named like an enum shadows
# it for field reads, but variant construction and patterns
# still resolve to the enum, as in the checker.
cat >enumshadow.ache <<'EOF'
enum len { A(int), B }
struct S { B: int }
enum E { A(int), B }
fn main() {
    print(len("hi"))
    print(match len.A(3) { len.A(v) => v, len.B => 0 })
    let E = S(7)
    print(E.B)
    print(match E.A(3) { E.A(v) => v, E.B => 0 })
}
EOF
enum_probe enumshadow
# Equality snapshots the left operand before the right side
# runs, and a struct argument copies before later arguments
# can mutate the source.
cat >enumflip.ache <<'EOF'
enum E { A(int), B(int) }
struct P { x: int }
let mut e = E.A(1)
let mut g = P(1)
fn flip() -> E { e = E.B(2) return E.A(1) }
fn bump() -> int { g.x = 2 return 0 }
fn f(p: P, n: int) -> int { return p.x }
fn main() {
    print(e == flip())
    print(f(g, bump()))
}
EOF
enum_probe enumflip
echo "PASS native enum/match probes against C reference"
# Unsupported or invalid enum/match shapes must reject at compile
# time: rc 1, no output file, and the seed checker's
# diagnostic byte for byte. These are checker rejections.
# Non-exhaustive match is a
# checker rejection, not a subset limit.
enum_reject() {
    seed_reject "$1.ache"
}
# Checker rejections: struct/enum payload, unknown variant in a
# constructor and in a pattern, a pattern from a different enum,
# wrong payload kind, wrong payload arity in constructors and
# patterns, print(enum), enum arithmetic and ordering, comparing
# or assigning different enum types, non-exhaustive match on
# enum/int/bool/string, a wildcard arm that is not last, a
# duplicate arm, arms of different types, and assigning to a
# match binder.
cat >rej-enum-struct-payload.ache <<'EOF'
struct Point {
    x: int,
    y: int
}
enum E {
    P(Point),
    Empty
}
fn main() {
    print(1)
}
EOF
cat >rej-enum-enum-payload.ache <<'EOF'
enum Inner {
    A(int),
    B
}
enum Outer {
    Wrap(Inner),
    Empty
}
fn main() {
    print(1)
}
EOF
cat >rej-enum-unknown-variant.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    let e = E.Nope(1)
    print(1)
}
EOF
cat >rej-match-unknown-variant.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    print(match E.Num(1) {
        E.Nope(n) => n,
        _ => 0
    })
}
EOF
cat >rej-match-wrong-enum.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
enum F {
    Num(int),
    Empty
}
fn main() {
    print(match E.Num(1) {
        F.Num(n) => n,
        _ => 0
    })
}
EOF
cat >rej-enum-payload-string-for-int.ache <<'EOF'
enum E {
    Num(int),
    Name(string),
    Empty
}
fn main() {
    let e = E.Num("hi")
    print(1)
}
EOF
cat >rej-enum-payload-int-for-string.ache <<'EOF'
enum E {
    Num(int),
    Name(string),
    Empty
}
fn main() {
    let e = E.Name(3)
    print(1)
}
EOF
cat >rej-enum-arity-missing.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    let e = E.Num()
    print(1)
}
EOF
cat >rej-enum-arity-extra.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    let e = E.Num(1, 2)
    print(1)
}
EOF
cat >rej-enum-arity-nopayload.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    let e = E.Empty(1)
    print(1)
}
EOF
cat >rej-enum-bare-payload.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    let e = E.Num
    print(1)
}
EOF
cat >rej-match-pattern-bare.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    print(match E.Num(1) {
        E.Num => 1,
        E.Empty => 0
    })
}
EOF
cat >rej-match-pattern-binder.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    print(match E.Empty {
        E.Num(n) => n,
        E.Empty(x) => x
    })
}
EOF
cat >rej-match-pattern-two-binders.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    print(match E.Num(1) {
        E.Num(a, b) => a + b,
        E.Empty => 0
    })
}
EOF
cat >rej-enum-print.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    let e = E.Num(1)
    print(e)
}
EOF
cat >rej-enum-arith.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    let e = E.Num(1)
    print(e + 1)
}
EOF
cat >rej-enum-order.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    print(E.Num(1) < E.Num(2))
}
EOF
cat >rej-enum-eq-different.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
enum F {
    Num(int),
    Empty
}
fn main() {
    print(E.Num(1) == F.Num(1))
}
EOF
cat >rej-enum-assign-different.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
enum F {
    Num(int),
    Empty
}
fn main() {
    let mut e = E.Num(1)
    e = F.Num(2)
    print(1)
}
EOF
cat >rej-match-nonexhaustive-enum.ache <<'EOF'
enum E {
    Num(int),
    Name(string),
    Empty
}
fn main() {
    print(match E.Num(1) {
        E.Num(n) => n,
        E.Empty => 0
    })
}
EOF
cat >rej-match-nonexhaustive-int.ache <<'EOF'
fn main() {
    print(match 1 {
        1 => 10,
        2 => 20
    })
}
EOF
cat >rej-match-nonexhaustive-bool.ache <<'EOF'
fn main() {
    print(match true {
        true => 10
    })
}
EOF
cat >rej-match-nonexhaustive-string.ache <<'EOF'
fn main() {
    print(match "a" {
        "a" => 10,
        "b" => 20
    })
}
EOF
cat >rej-match-wildcard-not-last.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    print(match E.Num(1) {
        _ => 0,
        E.Num(n) => n
    })
}
EOF
cat >rej-match-duplicate-arm.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    print(match E.Num(1) {
        E.Num(n) => n,
        E.Num(m) => m,
        E.Empty => 0
    })
}
EOF
cat >rej-match-arm-types.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    print(match E.Num(1) {
        E.Num(n) => n,
        E.Empty => "none"
    })
}
EOF
cat >rej-match-binder-assign.ache <<'EOF'
enum E {
    Num(int),
    Empty
}
fn main() {
    print(match E.Num(1) {
        E.Num(n) => n = 2,
        E.Empty => 0
    })
}
EOF
for name in rej-enum-struct-payload rej-enum-enum-payload rej-enum-unknown-variant \
            rej-match-unknown-variant rej-match-wrong-enum rej-enum-payload-string-for-int \
            rej-enum-payload-int-for-string rej-enum-arity-missing rej-enum-arity-extra \
            rej-enum-arity-nopayload rej-enum-bare-payload rej-match-pattern-bare \
            rej-match-pattern-binder rej-match-pattern-two-binders rej-enum-print \
            rej-enum-arith rej-enum-order rej-enum-eq-different \
            rej-enum-assign-different rej-match-nonexhaustive-enum rej-match-nonexhaustive-int \
            rej-match-nonexhaustive-bool rej-match-nonexhaustive-string rej-match-wildcard-not-last \
            rej-match-duplicate-arm rej-match-arm-types rej-match-binder-assign; do
    enum_reject "$name"
done
echo "PASS native enum/match rejections"

# Float fields and payloads, float match patterns, and the
# bool/int distinction the merged kinds keep: a bool pattern,
# payload, field or arm is kind 6, never int kind 1. An enum may
# take a reserved name (sort, copy) while the builtin call of
# the same name still dispatches to the builtin where the subset
# implements it (copy here; len above).
cat >structfloat.ache <<'EOF'
struct G {
    f: float,
    b: bool
}
fn main() {
    let mut g = G(1.5, true)
    g.f += 0.5
    print(g.f)
    print(g.b)
    let h = g
    print(h.f)
}
EOF
struct_probe structfloat
cat >enumfloat.ache <<'EOF'
enum E {
    Real(float),
    Flag(bool),
    Empty
}
fn main() {
    print(match E.Real(1.5) {
        E.Real(x) => x,
        E.Flag(b) => 0.0,
        E.Empty => 2.5
    })
    print(E.Real(1.5) == E.Real(1.5))
    print(E.Real(parse_float("nan")) == E.Real(parse_float("nan")))
    print(E.Real(parse_float("nan")) != E.Real(parse_float("nan")))
    print(E.Flag(true) == E.Flag(false))
    print(match 1.5 { 1.5 => 1, _ => 2 })
    print(match -0.0 { 0.0 => 1, _ => 2 })
    print(match parse_float("nan") { 0.0 => 1, _ => 2 })
    print(match 2.5 { _ => 7 })
    print(match true { true => 1, false => 2 })
}
EOF
enum_probe enumfloat
cat >enumreserved.ache <<'EOF'
enum sort { A(int), B }
enum copy { A(int), B }
fn main() {
    print(match sort.A(3) { sort.A(v) => v, sort.B => 0 })
    let a = [1, 2]
    let b = copy(a)
    print(len(b))
    print(match copy.A(4) { copy.A(v) => v, copy.B => 0 })
}
EOF
enum_probe enumreserved
echo "PASS native float and reserved-name enum probes"
# Checker rejections the merged kinds must keep: bool/int
# pattern, payload, field and arm mismatches, a wildcard match
# on a struct, map, array or void scrutinee (the lone _ does
# not bypass the scrutinee kind guard), reserved struct and
# binder names, an out-of-range int match pattern, and copy()
# of a struct or enum value.
cat >rej-match-bool-int-pattern.ache <<'EOF'
fn main() { print(match true { 1 => 1, _ => 2 }) }
EOF
cat >rej-match-int-bool-pattern.ache <<'EOF'
fn main() { print(match 1 { true => 1, _ => 2 }) }
EOF
cat >rej-enum-bool-for-int.ache <<'EOF'
enum E { A(int) }
fn main() { let e = E.A(true) print(1) }
EOF
cat >rej-struct-bool-for-int.ache <<'EOF'
struct P { x: int }
fn main() { let p = P(true) print(p.x) }
EOF
cat >rej-match-arm-bool-int.ache <<'EOF'
fn main() { print(match 1 { 1 => true, _ => 2 }) }
EOF
cat >rej-match-arm-int-bool.ache <<'EOF'
fn main() { print(match 1 { 1 => 1, _ => true }) }
EOF
cat >rej-match-wild-struct.ache <<'EOF'
struct P { x: int }
fn main() { print(match P(1) { _ => 1 }) }
EOF
cat >rej-match-wild-map.ache <<'EOF'
fn main() { let m = map_new() print(match m { _ => 1 }) }
EOF
cat >rej-match-wild-array.ache <<'EOF'
fn main() { print(match [1, 2] { _ => 1 }) }
EOF
cat >rej-match-wild-void.ache <<'EOF'
fn f() { print(1) }
fn main() { print(match f() { _ => 1 }) }
EOF
cat >rej-struct-reserved-sort.ache <<'EOF'
struct sort { x: int }
fn main() { print(1) }
EOF
cat >rej-struct-reserved-copy.ache <<'EOF'
struct copy { x: int }
fn main() { print(1) }
EOF
cat >rej-binder-reserved-sort.ache <<'EOF'
enum E { A(int), B }
fn main() { print(match E.A(1) { E.A(sort) => sort, E.B => 0 }) }
EOF
cat >rej-binder-reserved-copy.ache <<'EOF'
enum E { A(int), B }
fn main() { print(match E.A(1) { E.A(copy) => copy, E.B => 0 }) }
EOF
cat >rej-match-int-oob.ache <<'EOF'
fn main() { print(match 1 { 9223372036854775808 => 1, _ => 2 }) }
EOF
cat >rej-match-int-neg-oob.ache <<'EOF'
fn main() { print(match 1 { -9223372036854775809 => 1, _ => 2 }) }
EOF
cat >rej-copy-struct.ache <<'EOF'
struct P { x: int }
fn main() { let p = copy(P(1)) print(p.x) }
EOF
cat >rej-copy-enum.ache <<'EOF'
enum E { A(int) }
fn main() { let e = copy(E.A(1)) print(1) }
EOF
for name in rej-match-bool-int-pattern rej-match-int-bool-pattern \
            rej-enum-bool-for-int rej-struct-bool-for-int \
            rej-match-arm-bool-int rej-match-arm-int-bool \
            rej-match-wild-struct rej-match-wild-map \
            rej-match-wild-array rej-match-wild-void \
            rej-struct-reserved-sort rej-struct-reserved-copy \
            rej-binder-reserved-sort rej-binder-reserved-copy \
            rej-match-int-oob rej-match-int-neg-oob \
            rej-copy-struct rej-copy-enum; do
    enum_reject "$name"
    if "$tmp/seed" check "$name.ache" >/dev/null 2>&1; then
        echo "seed checker accepted merged-kind shape: $name"
        exit 1
    fi
done
echo "PASS native merged-kind rejections"
# String builtins parse_int, starts_with, ends_with, is_alpha,
# is_space, upper and lower: each probe must match the seed C
# backend byte for byte (stdout, stderr and exit status). The
# working directory is still $w, holding ./N3 and the probe
# sources written below.
nb_str1_probe() {
    local name=$1
    timeout 30 env -i PATH=/none ./N3 build "$name.ache" -o "$name.bin"
    "$tmp/seed" emit-c "$name.ache" >"$name.c"
    cc -O1 "$name.c" -o "$name.ref"
    probe_status=0
    timeout 30 env -i PATH=/none "./$name.bin" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || probe_status=$?
    probe_ref_status=0
    timeout 30 env -i PATH=/none "./$name.ref" \
        >"$tmp/reference.out" 2>"$tmp/reference.err" || probe_ref_status=$?
    [[ $probe_status == "$probe_ref_status" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
}
# parse_int: signs, surrounding space/tab/newline/carriage-return,
# leading zeros, and both ends of the int64 range.
cat >nb1-parse.ache <<'EOF'
fn main() {
    print(parse_int("0"))
    print(parse_int("-0"))
    print(parse_int("+42"))
    print(parse_int("-17"))
    print(parse_int("  123  "))
    print(parse_int("\t\n\r-456\r\n\t"))
    print(parse_int("0007"))
    print(parse_int("9223372036854775807"))
    print(parse_int("-9223372036854775808"))
    print(parse_int("  +9223372036854775807 "))
    print(parse_int("-9223372036854775807"))
    print(parse_int(str(-5)) + parse_int("5"))
    print(parse_int("10") * parse_int("-3"))
}
EOF
nb_str1_probe nb1-parse
# starts_with/ends_with: empty needle, empty haystack, a needle
# longer than the haystack, the whole string, case sensitivity,
# and high bytes.
cat >nb1-affix.ache <<'EOF'
fn main() {
    print(starts_with("hello", ""))
    print(ends_with("hello", ""))
    print(starts_with("", ""))
    print(ends_with("", ""))
    print(starts_with("", "a"))
    print(ends_with("", "a"))
    print(starts_with("hello", "hello"))
    print(ends_with("hello", "hello"))
    print(starts_with("hi", "hello"))
    print(ends_with("hi", "hello"))
    print(starts_with("hello", "he"))
    print(starts_with("hello", "lo"))
    print(ends_with("hello", "lo"))
    print(ends_with("hello", "he"))
    print(starts_with("hello", "Hello"))
    print(ends_with("hello", "LO"))
    print(starts_with(" hello", " "))
    print(ends_with("hello ", " "))
    print(starts_with(chr(128) + "x", chr(128)))
    print(ends_with("x" + chr(255), chr(255)))
    print(starts_with(chr(128) + "x", chr(255)))
    print(ends_with("x" + chr(255), chr(128)))
}
EOF
nb_str1_probe nb1-affix
# is_alpha/is_space: every boundary byte, values outside 0..255,
# vertical tab and form feed (not space in Ache), and a full
# 0..255 sweep counted.
cat >nb1-pred.ache <<'EOF'
fn main() {
    print(is_alpha(64))
    print(is_alpha(65))
    print(is_alpha(90))
    print(is_alpha(91))
    print(is_alpha(96))
    print(is_alpha(97))
    print(is_alpha(122))
    print(is_alpha(123))
    print(is_alpha(48))
    print(is_alpha(0))
    print(is_alpha(-1))
    print(is_alpha(255))
    print(is_alpha(256))
    print(is_space(8))
    print(is_space(9))
    print(is_space(10))
    print(is_space(11))
    print(is_space(12))
    print(is_space(13))
    print(is_space(32))
    print(is_space(33))
    print(is_space(0))
    print(is_space(-32))
    print(is_space(288))
    let mut alpha = 0
    let mut space = 0
    let mut c = 0
    while c < 256 {
        if is_alpha(c) { alpha += 1 }
        if is_space(c) { space += 1 }
        c += 1
    }
    print(alpha)
    print(space)
    let s = "aZ9 \t"
    let mut i = 0
    while i < len(s) {
        print(is_alpha(byte_at(s, i)))
        print(is_space(byte_at(s, i)))
        i += 1
    }
}
EOF
nb_str1_probe nb1-pred
# upper/lower: empty, non-letters and high bytes pass through,
# the input is not modified, and the result composes.
cat >nb1-case.ache <<'EOF'
fn main() {
    print("[" + upper("") + "]")
    print("[" + lower("") + "]")
    print(upper("abcXYZ019 _-!@#"))
    print(lower("abcXYZ019 _-!@#"))
    print(upper("already UPPER"))
    print(lower("already lower"))
    print(upper("Hello, World!"))
    print(lower("Hello, World!"))
    let s = "aBc"
    print(upper(s))
    print(lower(s))
    print(s)
    print(len(upper(s)))
    print(upper(lower("AbC")))
    print(lower(upper("AbC")))
    print(upper("a") == "A")
    print(lower("A") == "a")
    print(upper(chr(128) + "a" + chr(255) + "Z"))
    print(lower(chr(128) + "A" + chr(255) + "z"))
}
EOF
nb_str1_probe nb1-case
echo "PASS native string builtin probes against C reference"
# parse_int traps: stdout written before the trap is preserved,
# the exit status is 1, and stderr is exactly the C message.
cat >nb1-bad-empty.ache <<'EOF'
fn main() {
    print("before")
    print(parse_int(""))
    print("after")
}
EOF
nb_str1_probe nb1-bad-empty
cat >nb1-bad-sign.ache <<'EOF'
fn main() {
    print("before")
    print(parse_int("  +  "))
    print("after")
}
EOF
nb_str1_probe nb1-bad-sign
cat >nb1-bad-junk.ache <<'EOF'
fn main() {
    print("before")
    print(parse_int("12x"))
    print("after")
}
EOF
nb_str1_probe nb1-bad-junk
cat >nb1-bad-inner.ache <<'EOF'
fn main() {
    print("before")
    print(parse_int("1 2"))
    print("after")
}
EOF
nb_str1_probe nb1-bad-inner
cat >nb1-bad-vt.ache <<'EOF'
fn main() {
    print("before")
    print(parse_int(chr(11) + "1"))
    print("after")
}
EOF
nb_str1_probe nb1-bad-vt
cat >nb1-bad-ff.ache <<'EOF'
fn main() {
    print("before")
    print(parse_int("1" + chr(12)))
    print("after")
}
EOF
nb_str1_probe nb1-bad-ff
[[ $probe_status == 1 ]]
printf 'before\n' | cmp - "$tmp/actual.out"
printf 'parse_int: invalid integer\n' | cmp - "$tmp/actual.err"
cat >nb1-range-pos.ache <<'EOF'
fn main() {
    print("before")
    print(parse_int("9223372036854775808"))
    print("after")
}
EOF
nb_str1_probe nb1-range-pos
cat >nb1-range-neg.ache <<'EOF'
fn main() {
    print("before")
    print(parse_int("-9223372036854775809"))
    print("after")
}
EOF
nb_str1_probe nb1-range-neg
cat >nb1-range-huge.ache <<'EOF'
fn main() {
    print("before")
    print(parse_int("  +99999999999999999999999  "))
    print("after")
}
EOF
nb_str1_probe nb1-range-huge
[[ $probe_status == 1 ]]
printf 'before\n' | cmp - "$tmp/actual.out"
printf 'parse_int: integer out of range\n' | cmp - "$tmp/actual.err"
echo "PASS native parse_int traps"
# String search and shaping builtins: index_of, last_index_of,
# index_of_from, count, repeat, trim and trim_chars must match
# the seed C backend byte for byte (stdout, stderr and exit
# status), including empty needles and haystacks, overlapping
# hits, non-overlapping count, repeat of a non-positive count,
# all-whitespace trim and an empty trim_chars cutset.
nb_str2_probe() {
    local name=$1
    timeout 30 env -i PATH=/none ./N3 build "$name.ache" -o "$name.bin"
    "$tmp/seed" emit-c "$name.ache" >"$name.c"
    cc -O1 "$name.c" -o "$name.ref"
    probe_status=0
    timeout 30 env -i PATH=/none "./$name.bin" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || probe_status=$?
    probe_ref_status=0
    timeout 30 env -i PATH=/none "./$name.ref" \
        >"$tmp/reference.out" 2>"$tmp/reference.err" || probe_ref_status=$?
    [[ $probe_status == "$probe_ref_status" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
}
cat >nb2-search.ache <<'EOF'
fn main() {
    print(index_of("hello world", "world"))
    print(index_of("hello", "z"))
    print(index_of("hello", ""))
    print(index_of("", ""))
    print(index_of("", "a"))
    print(index_of("aaa", "aa"))
    print(last_index_of("hello world hello", "hello"))
    print(last_index_of("aaa", "aa"))
    print(last_index_of("hello", ""))
    print(last_index_of("", ""))
    print(last_index_of("", "a"))
    print(last_index_of("hello", "z"))
    print(index_of_from("abcabc", "bc", 0))
    print(index_of_from("abcabc", "bc", 2))
    print(index_of_from("abcabc", "bc", 4))
    print(index_of_from("abc", "", 3))
    print(index_of_from("abc", "", 0))
    print(index_of_from("", "", 0))
    print(index_of_from("abc", "c", 3))
    print(count("aaa", "aa"))
    print(count("aaaa", "aa"))
    print(count("abcabc", "abc"))
    print(count("hello", ""))
    print(count("", ""))
    print(count("", "a"))
    print(count("hello", "z"))
    print(count("aaaa", "a"))
}
EOF
nb_str2_probe nb2-search
cat >nb2-shape.ache <<'EOF'
fn main() {
    print("[" + repeat("ab", 3) + "]")
    print("[" + repeat("ab", 1) + "]")
    print("[" + repeat("ab", 0) + "]")
    print("[" + repeat("ab", -5) + "]")
    print("[" + repeat("", 100) + "]")
    print(len(repeat("", 9223372036854775807)))
    print(len(repeat("x", 1000)))
    print("[" + trim("  hello  ") + "]")
    print("[" + trim("     ") + "]")
    print(len(trim("     ")))
    print("[" + trim("") + "]")
    print("[" + trim(" " + chr(9) + chr(10) + chr(13) + "hi" +
                     chr(13) + chr(10) + chr(9) + " ") + "]")
    print("[" + trim("no-trim") + "]")
    print("[" + trim_chars("xxhelloxx", "x") + "]")
    print("[" + trim_chars("xyxhelloxyx", "xy") + "]")
    print("[" + trim_chars("  hello  ", "") + "]")
    print("[" + trim_chars("aaaa", "a") + "]")
    print(len(trim_chars("aaaa", "a")))
    print("[" + trim_chars("", "x") + "]")
    print("[" + trim_chars("hello", "z") + "]")
}
EOF
nb_str2_probe nb2-shape
echo "PASS native string search and shaping probes against C reference"
# index_of_from outside 0..len(s) traps with the seed message,
# exit 1, stdout before the trap preserved.
cat >nb2-from-oob-high.ache <<'EOF'
fn main() {
    print("before")
    print(index_of_from("abc", "b", 4))
    print("after")
}
EOF
nb_str2_probe nb2-from-oob-high
[[ $probe_status == 1 ]]
printf 'before\n' | cmp - "$tmp/actual.out"
printf 'index_of_from out of bounds\n' | cmp - "$tmp/actual.err"
cat >nb2-from-oob-neg.ache <<'EOF'
fn main() {
    print("before")
    print(index_of_from("abc", "b", -1))
    print("after")
}
EOF
nb_str2_probe nb2-from-oob-neg
[[ $probe_status == 1 ]]
printf 'before\n' | cmp - "$tmp/actual.out"
printf 'index_of_from out of bounds\n' | cmp - "$tmp/actual.err"
echo "PASS native index_of_from out of bounds trap"
# A repeat result too large to build traps the same way.
cat >nb2-repeat-huge.ache <<'EOF'
fn main() {
    print("before")
    print(len(repeat("ab", 9223372036854775807)))
    print("after")
}
EOF
nb_str2_probe nb2-repeat-huge
[[ $probe_status == 1 ]]
printf 'before\n' | cmp - "$tmp/actual.out"
printf 'repeat: result too large\n' | cmp - "$tmp/actual.err"
echo "PASS native repeat too large trap"
# Wrong kinds and arities reject at compile time: rc 1, no
# output file, empty stdout, the checker's diagnostic.
nb2_reject() {
    seed_reject "$1.ache"
}
cat >nb2-rej-index-of-type.ache <<'EOF'
fn main() {
    print(index_of(1, "a"))
}
EOF
cat >nb2-rej-last-index-of-type.ache <<'EOF'
fn main() {
    print(last_index_of("a", 2))
}
EOF
cat >nb2-rej-index-of-from-type.ache <<'EOF'
fn main() {
    print(index_of_from("a", "b", "c"))
}
EOF
cat >nb2-rej-count-arity.ache <<'EOF'
fn main() {
    print(count("a"))
}
EOF
cat >nb2-rej-repeat-type.ache <<'EOF'
fn main() {
    print(repeat("a", "b"))
}
EOF
cat >nb2-rej-trim-type.ache <<'EOF'
fn main() {
    print(trim(1))
}
EOF
cat >nb2-rej-trim-chars-type.ache <<'EOF'
fn main() {
    print(trim_chars("a", 1))
}
EOF
for name in nb2-rej-index-of-type nb2-rej-last-index-of-type \
            nb2-rej-index-of-from-type nb2-rej-count-arity \
            nb2-rej-repeat-type nb2-rej-trim-type \
            nb2-rej-trim-chars-type; do
    nb2_reject "$name"
done
echo "PASS native string builtin rejections"
# pad_left, pad_right, replace and fields: each probe must match
# the seed C backend byte for byte (stdout, stderr, exit status).
nb_str3_probe() {
    local name=$1
    timeout 30 env -i PATH=/none ./N3 build "$name.ache" -o "$name.bin"
    "$tmp/seed" emit-c "$name.ache" >"$name.c"
    cc -O1 "$name.c" -o "$name.ref"
    probe_status=0
    timeout 30 env -i PATH=/none "./$name.bin" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || probe_status=$?
    probe_ref_status=0
    timeout 30 env -i PATH=/none "./$name.ref" \
        >"$tmp/reference.out" 2>"$tmp/reference.err" || probe_ref_status=$?
    [[ $probe_status == "$probe_ref_status" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
}
# Cycling and truncated pads, width at/below the string length,
# zero and negative widths, an empty string, an empty pad when no
# padding is needed (no trap), and composition. Padding is by
# byte, so a chr(200) pad is one byte per cycle.
cat >nb3-pad.ache <<'EOF'
let g = pad_left("g", 4, ".")
fn main() {
    print(g)
    print(pad_left("ab", 7, "xy"))
    print(pad_right("ab", 7, "xy"))
    print(pad_left("ab", 5, "xyz"))
    print(pad_right("ab", 5, "xyz"))
    print(pad_left("ab", 3, "longpad"))
    print(pad_right("ab", 3, "longpad"))
    print(pad_left("abcdef", 6, "x"))
    print(pad_right("abcdef", 3, "x"))
    print(pad_left("abcdef", 0, "x"))
    print(pad_right("ab", -5, "x"))
    print(pad_left("ab", -9223372036854775807 - 1, ""))
    print(pad_left("abcdef", 3, ""))
    print(pad_right("abcdef", 6, ""))
    print(pad_left("", 3, "0"))
    print(pad_right("", 4, "ab"))
    print(pad_left("", 0, ""))
    print(pad_right("", -1, ""))
    print(pad_left("x", 4, chr(200)))
    print(len(pad_left("x", 4, chr(200))))
    print(pad_left(pad_right("mid", 6, "-"), 9, "="))
    print(pad_left("7", 3, "0") == "007")
    print(len(pad_right("", 1000, "abc")))
    print(slice(pad_right("", 1000, "abc"), 997, 1000))
    print(slice(pad_left("", 1000, "abc"), 0, 3))
}
EOF
nb_str3_probe nb3-pad
# Non-overlapping left-to-right replacement: "aa" in "aaa" hits
# once, a replacement that itself contains the needle is not
# rescanned, an empty from returns the string, an empty to
# deletes, and a miss or an over-long from returns a copy.
cat >nb3-replace.ache <<'EOF'
fn main() {
    print(replace("aaa", "aa", "b"))
    print(replace("aaaa", "aa", "bb"))
    print(replace("aaaaa", "aa", "aaa"))
    print(replace("ababab", "aba", "X"))
    print(replace("aaaaab", "aaab", "X"))
    print(replace("a", "a", "aa"))
    print(replace("aa", "a", "aa"))
    print(replace("hello", "", "x"))
    print(replace("", "", "x"))
    print(replace("", "a", "b"))
    print(replace("abcabc", "abc", ""))
    print(replace("xyz", "q", "w"))
    print(replace("ab", "abc", "w"))
    print(replace("whole", "whole", "replaced"))
    print(replace("aabaa", "aa", "c"))
    print(replace("one two one", "one", "three"))
    print(replace(replace("a-b-c", "-", "_"), "_", "+"))
    let mut big = ""
    let mut i = 0
    while i < 1000 {
        big += "ab"
        i += 1
    }
    print(len(replace(big, "ab", "xyz")))
    print(len(replace(big, "ba", "")))
    print(slice(replace(big, "ab", "xyz"), 0, 9))
}
EOF
nb_str3_probe nb3-replace
# fields splits on runs of space/tab/newline/CR only: empty and
# all-space strings give an empty array, leading and trailing
# runs are skipped, and vertical tab / form feed are ordinary
# field bytes, as in C.
cat >nb3-fields.ache <<'EOF'
let g = fields("global fields here")
fn show(s: string) {
    let fs = fields(s)
    print(len(fs))
    for i in 0..len(fs) {
        print("[" + fs[i] + "]")
    }
}
fn main() {
    print(len(g))
    print(g[1])
    show("")
    show("   ")
    show(" \t\n\r ")
    show("one")
    show("  one  two\tthree\nfour\rfive  ")
    show("a\t\tb\n\nc\r\rd   e")
    show("\tx\n")
    show("a" + chr(11) + "b c" + chr(12) + "d")
    let fs = fields("x yy zzz")
    print(len(fs))
    print(fs[0] + fs[1] + fs[2])
    for w in fields("for in fields") {
        print(w)
    }
    let mut mut_fs = fields("push onto me")
    push(mut_fs, "!")
    print(len(mut_fs))
    print(mut_fs[3])
    print(join(fields("join these fields"), ""))
    print(fields(replace("a,b,c", ",", " "))[1])
    print(fields(pad_right("pad", 7, " x"))[1])
    let mut big = ""
    let mut i = 0
    while i < 1000 {
        big += " w" + str(i)
        i += 1
    }
    let many = fields(big)
    print(len(many))
    print(many[0])
    print(many[999])
}
EOF
nb_str3_probe nb3-fields
echo "PASS native pad/replace/fields probes against C reference"
# Pad traps: an empty pad traps only when padding is needed, and
# a width past SIZE_MAX / 4 traps as too large before allocating.
# (The replace too-large guard needs a hit count and growth whose
# product overflows SIZE_MAX, unreachable with allocatable
# strings, so it has no runtime probe.) Stdout before the trap is
# preserved and the exit status is 1, exactly as in C.
cat >nb3-pad-left-empty.ache <<'EOF'
fn main() {
    print("before")
    print(pad_left("ab", 5, ""))
    print("after")
}
EOF
nb_str3_probe nb3-pad-left-empty
[[ $probe_status == 1 ]]
printf 'before\n' | cmp - "$tmp/actual.out"
printf 'pad_left: empty pad\n' | cmp - "$tmp/actual.err"
cat >nb3-pad-right-empty.ache <<'EOF'
fn main() {
    print("before")
    print(pad_right("ab", 5, ""))
    print("after")
}
EOF
nb_str3_probe nb3-pad-right-empty
[[ $probe_status == 1 ]]
printf 'before\n' | cmp - "$tmp/actual.out"
printf 'pad_right: empty pad\n' | cmp - "$tmp/actual.err"
cat >nb3-pad-left-large.ache <<'EOF'
fn main() {
    print("before")
    print(pad_left("ab", 4611686018427387904, "x"))
    print("after")
}
EOF
nb_str3_probe nb3-pad-left-large
[[ $probe_status == 1 ]]
printf 'before\n' | cmp - "$tmp/actual.out"
printf 'pad_left: result too large\n' | cmp - "$tmp/actual.err"
cat >nb3-pad-right-large.ache <<'EOF'
fn main() {
    print("before")
    print(pad_right("ab", 4611686018427387904, "x"))
    print("after")
}
EOF
nb_str3_probe nb3-pad-right-large
[[ $probe_status == 1 ]]
printf 'before\n' | cmp - "$tmp/actual.out"
printf 'pad_right: result too large\n' | cmp - "$tmp/actual.err"
echo "PASS native pad traps"
# Wrong arity or argument kinds must reject at compile time.
nb3_reject() {
    seed_reject "$1.ache"
}
cat >nb3-rej-pad-arity.ache <<'EOF'
fn main() {
    print(pad_left("a", 2))
}
EOF
cat >nb3-rej-pad-string.ache <<'EOF'
fn main() {
    print(pad_left(1, 2, "x"))
}
EOF
cat >nb3-rej-pad-width.ache <<'EOF'
fn main() {
    print(pad_right("a", "b", "x"))
}
EOF
cat >nb3-rej-pad-pad.ache <<'EOF'
fn main() {
    print(pad_right("a", 2, 3))
}
EOF
cat >nb3-rej-replace-arity.ache <<'EOF'
fn main() {
    print(replace("a", "b"))
}
EOF
cat >nb3-rej-replace-from.ache <<'EOF'
fn main() {
    print(replace("a", 1, "b"))
}
EOF
cat >nb3-rej-fields-arity.ache <<'EOF'
fn main() {
    print(len(fields("a", "b")))
}
EOF
cat >nb3-rej-fields-type.ache <<'EOF'
fn main() {
    print(len(fields(1)))
}
EOF
cat >nb3-rej-fields-print.ache <<'EOF'
fn main() {
    print(fields("a b"))
}
EOF
for name in nb3-rej-pad-arity nb3-rej-pad-string nb3-rej-pad-width \
            nb3-rej-pad-pad nb3-rej-replace-arity nb3-rej-replace-from \
            nb3-rej-fields-arity nb3-rej-fields-type nb3-rej-fields-print; do
    nb3_reject "$name"
done
echo "PASS native pad/replace/fields rejections"
# Path helpers: pure string operations on '/' only, matching the
# seed C backend byte for byte (stdout, stderr and exit status).
# Results print bracketed so empty strings stay visible, with
# equality and length comparisons alongside. No "." or ".."
# normalization anywhere, and path_join is not a sandbox: an
# absolute second argument replaces the first.
nb_path_probe() {
    local name=$1
    timeout 30 env -i PATH=/none ./N3 build "$name.ache" -o "$name.bin"
    "$tmp/seed" emit-c "$name.ache" >"$name.c"
    cc -O1 "$name.c" -o "$name.ref"
    probe_status=0
    timeout 30 env -i PATH=/none "./$name.bin" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || probe_status=$?
    probe_ref_status=0
    timeout 30 env -i PATH=/none "./$name.ref" \
        >"$tmp/reference.out" 2>"$tmp/reference.err" || probe_ref_status=$?
    [[ $probe_status == "$probe_ref_status" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
}
# path_join: one slash at the seam, trailing slashes on the
# first argument trimmed down to a single leading one, empty
# arguments on either side, absolute second argument wins.
cat >nb4-join.ache <<'EOF'
fn show(a: string, b: string) {
    print("[" + path_join(a, b) + "]")
    print(len(path_join(a, b)))
}
fn main() {
    show("a", "b")
    show("a/", "b")
    show("a//", "b")
    show("a///", "b")
    show("/", "b")
    show("//", "b")
    show("///", "b")
    show("", "b")
    show("a", "")
    show("a/", "")
    show("a//", "")
    show("/", "")
    show("//", "")
    show("", "")
    show("", "/x")
    show("a", "/x")
    show("/a/b", "/c/d")
    show("a", "/")
    show("a", "//")
    show("a", "b/c")
    show("a", "b/")
    show("a/", "/b/")
    show(".", "b")
    show("..", "b")
    show("a", "..")
    show("a", ".")
    show("a/./b", "c")
    show("a/../b", "c")
    show(" ", " ")
    show("a b", "c d")
    show("a\\b", "c")
    print(path_join("a", "/x") == "/x")
    print(path_join("", "b") == "b")
    print(path_join("a/", "") == "a")
    print(path_join("/", "b") == "/b")
    print(path_join("a", "b") == "a/b")
    print(path_join("a", "b") == "a//b")
    print(path_join(path_join("a", "b"), "c"))
    print(path_join("a", path_join("b", "c")))
    print(path_join(path_join("/a/", "/b/"), "c"))
    let mut p = path_join("home", "user")
    p = path_join(p, "docs")
    print(p)
    print(path_join(p, ""))
}
EOF
nb_path_probe nb4-join
# path_dir / path_base: trailing slashes trim first, repeated
# slashes before the base collapse, the dir of a bare name is
# "", of "/x" is "/", of "/" or "//" is "/", of "" is ""; the
# base of "/" or "" is "". Backslash is an ordinary byte.
cat >nb4-dirbase.ache <<'EOF'
fn show(p: string) {
    print("[" + path_dir(p) + "][" + path_base(p) + "]")
    print(len(path_dir(p)))
    print(len(path_base(p)))
}
fn main() {
    show("")
    show("/")
    show("//")
    show("///")
    show("a")
    show("a/")
    show("a//")
    show("/a")
    show("/a/")
    show("/a/b")
    show("a/b")
    show("a/b/")
    show("a/b//")
    show("a//b")
    show("a///b")
    show("//a//b//")
    show("/a//b")
    show("////a")
    show("a////")
    show(".")
    show("..")
    show("./a")
    show("../a")
    show("a/.")
    show("a/..")
    show(".hidden")
    show("a/.hidden")
    show("a.b/c")
    show("a/b.c")
    show(" ")
    show("a b/c d")
    show("a\\b")
    show("a/b/c/d/e")
    print(path_dir("a") == "")
    print(path_dir("/x") == "/")
    print(path_dir("/") == "/")
    print(path_dir("") == "")
    print(path_base("/") == "")
    print(path_base("") == "")
    print(path_base("a/b/") == "b")
    print(path_dir("a//b") == "a")
    print(path_dir(path_dir("a/b/c")))
    print(path_base(path_dir("a/b/c")))
    print(path_dir(path_base("a/b/c")) == "")
}
EOF
nb_path_probe nb4-dirbase
# path_ext / path_stem: the extension keeps its dot, leading
# dots of the base name are not an extension (".gitignore" and
# ".." have none), a dot in a directory part does not count,
# and trailing slashes trim before the scan.
cat >nb4-extstem.ache <<'EOF'
fn show(p: string) {
    print("[" + path_ext(p) + "][" + path_stem(p) + "]")
    print(len(path_ext(p)))
    print(len(path_stem(p)))
}
fn main() {
    show("a.txt")
    show("a.tar.gz")
    show("a")
    show("a.")
    show(".gitignore")
    show("..")
    show(".")
    show("...")
    show("..a")
    show("..a.txt")
    show(".a.b")
    show("a.b/c")
    show("a.b/c.d")
    show("dir/.hidden")
    show("dir/.hidden.txt")
    show("a/b.txt/")
    show("a/b.txt//")
    show("")
    show("/")
    show("//")
    show("a/")
    show(".txt")
    show("x/.txt")
    show("a..b")
    show("a...")
    show("..txt.")
    show("a.b.")
    show("noext/")
    show("a. b")
    show("/a.b/c.tar.gz")
    print(path_ext("a.tar.gz") == ".gz")
    print(path_stem("a.tar.gz") == "a.tar")
    print(path_ext(".gitignore") == "")
    print(path_stem(".gitignore") == ".gitignore")
    print(path_ext("a.b/c") == "")
    print(path_stem("a.b/c") == "c")
    print(path_ext("a.") == ".")
    print(path_stem("a.") == "a")
    print(path_stem(path_base("x/y.txt")))
    print(path_ext(path_join("x", "y.txt")))
}
EOF
nb_path_probe nb4-extstem
# Composition: globals initialized with path calls, string
# parameters and returns, nesting, arrays and map keys holding
# results, and a long path built in a loop.
cat >nb4-compose.ache <<'EOF'
let g = path_join("/etc", "ache.conf")
let h = path_dir("/x/y")
fn leaf(p: string) -> string {
    return path_stem(path_base(p))
}
fn main() {
    print(g)
    print(h)
    print(path_ext(g))
    print(leaf("/a/b/c.txt"))
    print(leaf("plain"))
    print(path_base(path_join("a/b", "c.txt")))
    print(path_dir(path_join("a", "b/c")))
    print(path_join(path_dir("/a/b.txt"), path_stem("/a/b.txt")))
    let ps = ["/a/b.txt", "c", ".hidden", "d/e.tar.gz", "/", ""]
    for p in ps {
        print("[" + path_dir(p) + "][" + path_base(p) + "][" +
              path_ext(p) + "][" + path_stem(p) + "]")
    }
    let mut m = map_new()
    map_set(m, path_join("a", "b"), 7)
    print(map_get(m, "a/b"))
    print(map_has(m, path_join("a/", "b")))
    let mut s = ""
    let mut i = 0
    while i < 2000 {
        s += "abcd/"
        i += 1
    }
    print(len(s))
    print(len(path_join(s, "leaf.txt")))
    print(path_base(s))
    print(len(path_dir(s)))
    print(path_ext(path_join(s, "leaf.txt")))
    print(path_stem(path_join(s, "leaf.txt")))
    print(path_join(s, "/abs") == "/abs")
    let mut q = "a"
    q = path_join(q, "b")
    q = path_join(q, "c.txt")
    print(q)
    print(path_dir(q) + "|" + path_base(q))
}
EOF
nb_path_probe nb4-compose
echo "PASS native path builtins"
# Wrong arity, wrong kinds and reserved names must reject at
# compile time: rc 1, no output file, empty stdout, the exact
# checker diagnostic.
nb_path_reject() {
    seed_reject "$1.ache"
}
cat >nb4-rej-join-arity1.ache <<'EOF'
fn main() {
    print(path_join("a"))
}
EOF
cat >nb4-rej-join-arity3.ache <<'EOF'
fn main() {
    print(path_join("a", "b", "c"))
}
EOF
cat >nb4-rej-dir-arity0.ache <<'EOF'
fn main() {
    print(path_dir())
}
EOF
cat >nb4-rej-ext-arity2.ache <<'EOF'
fn main() {
    print(path_ext("a.txt", "b"))
}
EOF
cat >nb4-rej-join-type1.ache <<'EOF'
fn main() {
    print(path_join(3, "b"))
}
EOF
cat >nb4-rej-join-type2.ache <<'EOF'
fn main() {
    print(path_join("a", 3))
}
EOF
cat >nb4-rej-dir-type.ache <<'EOF'
fn main() {
    print(path_dir(3))
}
EOF
cat >nb4-rej-base-type.ache <<'EOF'
fn main() {
    print(path_base(["a"]))
}
EOF
cat >nb4-rej-ext-type.ache <<'EOF'
fn main() {
    let mut m = map_new()
    print(path_ext(m))
}
EOF
cat >nb4-rej-stem-type.ache <<'EOF'
fn main() {
    print(path_stem(true))
}
EOF
cat >nb4-rej-decl-fn.ache <<'EOF'
fn path_base(p: string) -> string {
    return p
}
fn main() {
    print(path_base("a/b"))
}
EOF
cat >nb4-rej-decl-let.ache <<'EOF'
fn main() {
    let path_join = "x"
    print(path_join)
}
EOF
nb_path_reject nb4-rej-join-arity1 "arity path_join"
nb_path_reject nb4-rej-join-arity3 "arity path_join"
nb_path_reject nb4-rej-dir-arity0 "arity path_dir"
nb_path_reject nb4-rej-ext-arity2 "arity path_ext"
nb_path_reject nb4-rej-join-type1 "path_join type"
nb_path_reject nb4-rej-join-type2 "path_join type"
nb_path_reject nb4-rej-dir-type "path_dir type"
nb_path_reject nb4-rej-base-type "path_base type"
nb_path_reject nb4-rej-ext-type "path_ext type"
nb_path_reject nb4-rej-stem-type "path_stem type"
nb_path_reject nb4-rej-decl-fn "reserved name path_base"
nb_path_reject nb4-rej-decl-let "reserved name path_join"
echo "PASS native path rejections"
# Time and int abs/min/max, differentially against the seed C
# backend (stdout, stderr and exit status byte for byte). Raw
# clock readings differ between the two runs, so the clock
# probe prints only booleans both backends must agree on:
# now_ms past a fixed epoch bound and monotonic_ms never going
# backwards across a sleep. abs/min/max here are the int forms;
# the float forms are covered by the float differential below.
nb5_probe() {
    local name=$1
    timeout 30 env -i PATH=/none ./N3 build "$name.ache" -o "$name.bin"
    "$tmp/seed" emit-c "$name.ache" >"$name.c"
    cc -O1 "$name.c" -o "$name.ref"
    nb5_status=0
    timeout 30 env -i PATH=/none "./$name.bin" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || nb5_status=$?
    nb5_ref_status=0
    timeout 30 env -i PATH=/none "./$name.ref" \
        >"$tmp/reference.out" 2>"$tmp/reference.err" || nb5_ref_status=$?
    [[ $nb5_status == "$nb5_ref_status" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
}
cat >nb5-absminmax.ache <<'EOF'
let mut n = 0
fn bump(v: int) -> int { n += 1 return v + n }
fn main() {
    print(abs(0))
    print(abs(7))
    print(abs(-7))
    print(abs(9223372036854775807))
    print(abs(-9223372036854775807))
    print(min(3, 9))
    print(min(9, 3))
    print(min(-5, -5))
    print(min(0, -1))
    print(max(3, 9))
    print(max(9, 3))
    print(max(-5, -5))
    print(max(0, -1))
    print(min(-9223372036854775807 - 1, 9223372036854775807))
    print(max(-9223372036854775807 - 1, 9223372036854775807))
    print(abs(min(-3, 2)))
    print(max(abs(-10), min(4, 20)))
    print(min(bump(10), bump(0)))
    print(n)
    print(max(bump(0), bump(10)))
    print(n)
}
EOF
nb5_probe nb5-absminmax
# abs of the smallest int traps with the seed's message and
# exit 1, after the earlier output.
cat >nb5-abs-overflow.ache <<'EOF'
fn main() {
    print(1)
    print(abs(-9223372036854775807 - 1))
    print(2)
}
EOF
nb5_probe nb5-abs-overflow
cat >nb5-sleep.ache <<'EOF'
fn main() {
    sleep_ms(0)
    print(1)
    sleep_ms(5)
    print(2)
}
EOF
nb5_probe nb5-sleep
cat >nb5-sleep-negative.ache <<'EOF'
fn main() {
    print(1)
    sleep_ms(-1)
    print(2)
}
EOF
nb5_probe nb5-sleep-negative
cat >nb5-clock.ache <<'EOF'
fn main() {
    print(now_ms() > 1700000000000)
    let a = monotonic_ms()
    sleep_ms(5)
    let b = monotonic_ms()
    print(b >= a)
    print(monotonic_ms() >= b)
    print(now_ms() > 1700000000000)
}
EOF
nb5_probe nb5-clock
# Arity, kind and void-position misuse reject at compile time:
# rc 1, no output file, the checker's diagnostic.
cat >nb5-rej-now-arity.ache <<'EOF'
fn main() { print(now_ms(1)) }
EOF
cat >nb5-rej-sleep-value.ache <<'EOF'
fn main() { let x = sleep_ms(1) print(x) }
EOF
cat >nb5-rej-abs-type.ache <<'EOF'
fn main() { print(abs("x")) }
EOF
cat >nb5-rej-min-arity.ache <<'EOF'
fn main() { print(min(1)) }
EOF
for name in nb5-rej-now-arity nb5-rej-sleep-value \
            nb5-rej-abs-type nb5-rej-min-arity; do
    seed_reject "$name.ache"
done
echo "PASS native time and abs/min/max probes against C reference"
# Array mutators: pop, remove_at, insert, clear, truncate and
# swap on int and string arrays, differentially against the seed
# C backend (stdout, stderr and exit status byte for byte), traps
# included. Arrays cannot be parameters in this subset, so the
# show helper reads a global alias.
nb_arr_probe() {
    local name=$1
    timeout 30 env -i PATH=/none ./N3 build "$name.ache" -o "$name.bin"
    "$tmp/seed" emit-c "$name.ache" >"$name.c"
    cc -O1 "$name.c" -o "$name.ref"
    probe_status=0
    timeout 30 env -i PATH=/none "./$name.bin" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || probe_status=$?
    probe_ref_status=0
    timeout 30 env -i PATH=/none "./$name.ref" \
        >"$tmp/reference.out" 2>"$tmp/reference.err" || probe_ref_status=$?
    [[ $probe_status == "$probe_ref_status" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
}
# A trap probe must also match the exact expected stderr line,
# not merely agree with the reference.
nb_arr_trap() {
    local name=$1
    local expected=$2
    nb_arr_probe "$name"
    [[ $probe_status == 1 ]]
    printf '%s\n' "$expected" | cmp - "$tmp/actual.err"
    printf 'before\n' | cmp - "$tmp/actual.out"
}
nb_arr_reject() {
    seed_reject "$1.ache"
}
# Insert at the front, middle and end (index == length appends),
# pop, remove_at at both ends and the middle, swap including
# i == j, truncate shorter and to the same length, clear and
# reuse, on int and string arrays; then growth by inserting at
# the front, the end and the middle well past the first buffer,
# draining by pop and by remove_at from the front.
cat >nb6-basic.ache <<'EOF'
let mut shown = [0]
fn show() {
    let a = shown
    let mut i = 0
    while i < len(a) { print(a[i]) i += 1 }
    print(len(a))
}
fn main() {
    let mut a = [10, 20, 30]
    insert(a, 0, 5)
    insert(a, 2, 15)
    insert(a, len(a), 40)
    shown = a
    show()
    print(pop(a))
    print(remove_at(a, 0))
    print(remove_at(a, 1))
    swap(a, 0, 2)
    swap(a, 1, 1)
    shown = a
    show()
    truncate(a, 2)
    shown = a
    show()
    truncate(a, 2)
    print(len(a))
    clear(a)
    shown = a
    show()
    insert(a, 0, 7)
    print(a[0])
    truncate(a, 0)
    print(len(a))
    insert(a, len(a), 8)
    print(a[0])
    let mut r = [1, 2, 3, 4, 5]
    swap(r, 0, 4)
    swap(r, 1, 3)
    shown = r
    show()
    let mut s = ["b", "d"]
    insert(s, 0, "a")
    insert(s, 2, "c")
    insert(s, len(s), "e")
    print(pop(s))
    print(remove_at(s, 1))
    swap(s, 0, 2)
    print(s[0])
    print(s[1])
    print(s[2])
    truncate(s, 1)
    print(len(s))
    print(s[0])
    clear(s)
    print(len(s))
    insert(s, 0, "z")
    print(s[0])
    let mut g = [0]
    let mut i = 1
    while i < 50 { insert(g, 0, i) i += 1 }
    print(len(g))
    print(g[0])
    print(g[49])
    let mut h = [0]
    i = 1
    while i < 50 { insert(h, len(h), i) i += 1 }
    print(len(h))
    print(h[0])
    print(h[49])
    let mut m = [0]
    i = 1
    while i < 40 { insert(m, len(m) / 2, i) i += 1 }
    print(len(m))
    let mut sum = 0
    i = 0
    while i < len(m) { sum += m[i] i += 1 }
    print(sum)
    let mut total = 0
    while len(h) > 0 { total += pop(h) }
    print(total)
    print(len(h))
    insert(h, 0, 3)
    print(h[0])
    total = 0
    while len(m) > 0 { total += remove_at(m, 0) }
    print(total)
    print(len(m))
    clear(g)
    print(len(g))
    i = 0
    while i < 20 { insert(g, len(g), i * i) i += 1 }
    print(len(g))
    print(g[19])
}
EOF
nb_arr_probe nb6-basic
# A let mut alias shares its array, a global array mutated in a
# function, and argument evaluation order: a pop computing an
# index or a length runs before the outer mutator sees the array.
cat >nb6-alias.ache <<'EOF'
let mut g = [1, 2, 3]
fn grow_global() {
    insert(g, 0, 0)
    print(pop(g))
    print(remove_at(g, 0))
}
fn main() {
    let mut a = [10, 20, 30]
    let mut b = a
    insert(b, 1, 15)
    print(len(a))
    print(a[1])
    print(pop(b))
    print(len(a))
    print(remove_at(b, 0))
    print(a[0])
    swap(b, 0, 1)
    print(a[0])
    print(a[1])
    truncate(b, 1)
    print(len(a))
    clear(b)
    print(len(a))
    insert(a, 0, 7)
    print(b[0])
    grow_global()
    print(len(g))
    print(g[0])
    print(g[1])
    let mut e = [0, 1, 2]
    insert(e, pop(e), 99)
    print(len(e))
    print(e[0])
    print(e[1])
    print(e[2])
    let mut f = [5, 6, 1]
    print(remove_at(f, pop(f)))
    print(len(f))
    print(f[0])
    let mut t = [9, 9, 1]
    truncate(t, pop(t))
    print(len(t))
    print(t[0])
    let mut w = [2, 20, 30, 1]
    swap(w, 0, pop(w))
    print(len(w))
    print(w[0])
    print(w[1])
    print(w[2])
    let mut s = ["a", "b", "c"]
    insert(s, len(s), remove_at(s, 0))
    print(s[0])
    print(s[1])
    print(s[2])
}
EOF
nb_arr_probe nb6-alias
# Traps: exact stderr and exit 1, stdout up to the trap intact.
cat >nb6-trap-pop-empty.ache <<'EOF'
fn main() {
    print("before")
    let mut a = [1]
    clear(a)
    print(pop(a))
    print("after")
}
EOF
nb_arr_trap nb6-trap-pop-empty 'pop from empty array'
cat >nb6-trap-pop-empty-string.ache <<'EOF'
fn main() {
    print("before")
    let mut s = ["x"]
    let first = pop(s)
    print(pop(s))
}
EOF
nb_arr_trap nb6-trap-pop-empty-string 'pop from empty array'
cat >nb6-trap-remove-at-oob.ache <<'EOF'
fn main() {
    print("before")
    let mut a = [1, 2]
    print(remove_at(a, 2))
}
EOF
nb_arr_trap nb6-trap-remove-at-oob 'index out of bounds: 2 (len 2)'
cat >nb6-trap-remove-at-negative.ache <<'EOF'
fn main() {
    print("before")
    let mut a = [1, 2]
    print(remove_at(a, 0 - 3))
}
EOF
nb_arr_trap nb6-trap-remove-at-negative 'index out of bounds: -3 (len 2)'
cat >nb6-trap-insert-past-end.ache <<'EOF'
fn main() {
    print("before")
    let mut a = [1, 2]
    insert(a, 3, 9)
}
EOF
nb_arr_trap nb6-trap-insert-past-end 'index out of bounds: 3 (len 2)'
cat >nb6-trap-insert-negative.ache <<'EOF'
fn main() {
    print("before")
    let mut s = ["a", "b", "c"]
    insert(s, 0 - 1, "x")
}
EOF
nb_arr_trap nb6-trap-insert-negative 'index out of bounds: -1 (len 3)'
cat >nb6-trap-truncate-oob.ache <<'EOF'
fn main() {
    print("before")
    let mut a = [1, 2]
    truncate(a, 3)
}
EOF
nb_arr_trap nb6-trap-truncate-oob 'truncate out of bounds: 3 (len 2)'
cat >nb6-trap-truncate-negative.ache <<'EOF'
fn main() {
    print("before")
    let mut a = [1, 2]
    truncate(a, 0 - 1)
}
EOF
nb_arr_trap nb6-trap-truncate-negative 'truncate out of bounds: -1 (len 2)'
cat >nb6-trap-swap-oob-i.ache <<'EOF'
fn main() {
    print("before")
    let mut a = [1, 2]
    swap(a, 2, 0)
}
EOF
nb_arr_trap nb6-trap-swap-oob-i 'index out of bounds: 2 (len 2)'
cat >nb6-trap-swap-oob-j.ache <<'EOF'
fn main() {
    print("before")
    let mut a = [1, 2]
    swap(a, 0, 5)
}
EOF
nb_arr_trap nb6-trap-swap-oob-j 'index out of bounds: 5 (len 2)'
cat >nb6-trap-swap-negative.ache <<'EOF'
fn main() {
    print("before")
    let mut a = [1, 2]
    swap(a, 0, 0 - 2)
}
EOF
nb_arr_trap nb6-trap-swap-negative 'index out of bounds: -2 (len 2)'
# Mutating an immutable binding, a non-identifier target, a void
# mutator used as a value, and a wrong element type all reject
# cleanly: rc 1, no output file.
cat >nb6-rej-immutable-pop.ache <<'EOF'
fn main() {
    let a = [1, 2]
    print(pop(a))
}
EOF
cat >nb6-rej-immutable-remove-at.ache <<'EOF'
fn main() {
    let a = [1, 2]
    print(remove_at(a, 0))
}
EOF
cat >nb6-rej-immutable-insert.ache <<'EOF'
fn main() {
    let a = [1, 2]
    insert(a, 0, 9)
}
EOF
cat >nb6-rej-immutable-clear.ache <<'EOF'
fn main() {
    let a = [1, 2]
    clear(a)
}
EOF
cat >nb6-rej-immutable-truncate.ache <<'EOF'
fn main() {
    let a = [1, 2]
    truncate(a, 1)
}
EOF
cat >nb6-rej-immutable-swap.ache <<'EOF'
fn main() {
    let a = [1, 2]
    swap(a, 0, 1)
}
EOF
cat >nb6-rej-target-literal.ache <<'EOF'
fn main() {
    insert([1, 2], 0, 9)
}
EOF
cat >nb6-rej-void-insert.ache <<'EOF'
fn main() {
    let mut a = [1, 2]
    print(insert(a, 0, 9))
}
EOF
cat >nb6-rej-void-clear.ache <<'EOF'
fn main() {
    let mut a = [1, 2]
    print(clear(a))
}
EOF
cat >nb6-rej-insert-type.ache <<'EOF'
fn main() {
    let mut a = [1, 2]
    insert(a, 0, "x")
}
EOF
cat >nb6-rej-pop-type.ache <<'EOF'
fn main() {
    let mut n = 3
    print(pop(n))
}
EOF
for name in nb6-rej-immutable-pop nb6-rej-immutable-remove-at \
            nb6-rej-immutable-insert nb6-rej-immutable-clear \
            nb6-rej-immutable-truncate nb6-rej-immutable-swap \
            nb6-rej-target-literal nb6-rej-void-insert \
            nb6-rej-void-clear nb6-rej-insert-type \
            nb6-rej-pop-type; do
    nb_arr_reject "$name"
done
echo "PASS native array mutators"
# Shrinking the array inside for-in still visits the snapshot
# taken at entry, like the C backend: pop, clear and remove_at
# in the body cannot change what is visited.
cat >nb6-forin-shrink.ache <<'EOF'
fn main() {
    let mut a = [10, 20, 30, 40]
    for x in a {
        print(x)
        print(pop(a))
    }
    print(len(a))
    let mut b = ["p", "q", "r"]
    for y in b {
        print(y)
        clear(b)
    }
    print(len(b))
    let mut c = [1, 2, 3]
    for z in c {
        print(z)
        print(remove_at(c, 0))
    }
    print(len(c))
}
EOF
nb_arr_probe nb6-forin-shrink
printf '10\n40\n20\n30\n30\n20\n40\n10\n0\np\nq\nr\n0\n1\n1\n2\n2\n3\n3\n0\n' \
    | cmp - "$tmp/actual.out"
echo "PASS native for-in shrink snapshot differential"
# sort, sort_strings and reverse: each probe must match the seed
# C backend byte for byte (stdout, stderr and exit status), like
# the map probes above.
nb_sort_probe() {
    local name=$1
    timeout 30 env -i PATH=/none ./N3 build "$name.ache" -o "$name.bin"
    "$tmp/seed" emit-c "$name.ache" >"$name.c"
    cc -O1 "$name.c" -o "$name.ref"
    probe_status=0
    timeout 30 env -i PATH=/none "./$name.bin" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || probe_status=$?
    probe_ref_status=0
    timeout 30 env -i PATH=/none "./$name.ref" \
        >"$tmp/reference.out" 2>"$tmp/reference.err" || probe_ref_status=$?
    [[ $probe_status == "$probe_ref_status" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
}
# Duplicates, negatives and both int64 extremes, already-sorted
# and reverse-sorted input, empty and single-element no-ops, an
# alias seeing the sorted order, a global sorted in a function,
# and sorting again after a push.
cat >nb7-sort.ache <<'EOF'
let mut g = [9, -9, 9, 0]
fn sort_g() {
    sort(g)
}
fn main() {
    let mut xs = [5, -1, 3, 3, 0, 9223372036854775807,
                  -9223372036854775807 - 1, -5, 9223372036854775807,
                  -9223372036854775807 - 1]
    sort(xs)
    print(len(xs))
    for x in xs { print(x) }
    let mut sorted = [-3, -3, 0, 7, 7, 100]
    sort(sorted)
    for x in sorted { print(x) }
    let mut backwards = [100, 7, 7, 0, -3, -3]
    sort(backwards)
    for x in backwards { print(x) }
    let mut empty = []
    sort(empty)
    print(len(empty))
    let mut one = [42]
    sort(one)
    print(one[0])
    let mut ys = [3, 1, 2]
    let zs = ys
    sort(ys)
    print(zs[0])
    print(zs[1])
    print(zs[2])
    sort_g()
    for x in g { print(x) }
    push(ys, 0)
    push(ys, 2)
    sort(ys)
    print(len(ys))
    for x in ys { print(x) }
}
EOF
nb_sort_probe nb7-sort
# Bytewise string order: the empty string and prefixes first,
# case-sensitive, duplicates kept, chr(127) before chr(128) and
# chr(255) last; empty (from map_keys) and single-element
# no-ops, and an alias seeing the sorted order.
cat >nb7-sortstrings.ache <<'EOF'
fn main() {
    let mut ws = ["pear", "Apple", "apple", "pear", "", "app",
                  "apple", "Z", "z", "10", "2", "_x", "a", "aa", "aA"]
    sort_strings(ws)
    print(len(ws))
    for w in ws { print(w) }
    let mut hi = [chr(255), "z", chr(128), chr(127), "zz"]
    sort_strings(hi)
    print(len(hi))
    for w in hi { print(byte_at(w, 0)) }
    let mut m = map_new()
    let mut none = map_keys(m)
    sort_strings(none)
    print(len(none))
    let mut one = ["x"]
    sort_strings(one)
    print(one[0])
    let mut ys = ["c", "a", "b"]
    let zs = ys
    sort_strings(ys)
    print(zs[0])
    print(zs[1])
    print(zs[2])
    push(ys, "aa")
    sort_strings(ys)
    for w in ys { print(w) }
}
EOF
nb_sort_probe nb7-sortstrings
# Reverse either array kind in place: even and odd lengths,
# empty and single-element no-ops, reversing twice restores the
# original, an alias sees the reversal, and a global reversed
# in a function.
cat >nb7-reverse.ache <<'EOF'
let mut g = [1, 2, 3]
fn reverse_g() {
    reverse(g)
}
fn main() {
    let mut xs = [1, 2, 3, 4]
    reverse(xs)
    for x in xs { print(x) }
    let mut ys = [1, 2, 3]
    reverse(ys)
    for y in ys { print(y) }
    reverse(ys)
    for y in ys { print(y) }
    let mut empty = []
    reverse(empty)
    print(len(empty))
    let mut one = [42]
    reverse(one)
    print(one[0])
    let mut ws = ["a", "b", "c", "d", "e"]
    reverse(ws)
    for w in ws { print(w) }
    let mut m = map_new()
    let mut none = map_keys(m)
    reverse(none)
    print(len(none))
    let mut one_s = ["x"]
    reverse(one_s)
    print(one_s[0])
    let mut zs = [10, 20, 30]
    let alias = zs
    reverse(zs)
    print(alias[0])
    print(alias[2])
    reverse_g()
    for x in g { print(x) }
    let mut extremes = [9223372036854775807, 0,
                        -9223372036854775807 - 1]
    sort(extremes)
    reverse(extremes)
    for x in extremes { print(x) }
}
EOF
nb_sort_probe nb7-reverse
# 1000-element deterministic pseudo-random inputs: wide-range
# ints, narrow-range ints (heavy duplicates), ascending and
# descending ints, and shuffled strings. Sortedness is checked
# in the program itself, so a wrong order prints a nonzero
# violation count even where the endpoints happen to match,
# and every shuffled string is printed so the byte-for-byte
# comparison covers the full order; the large int array is
# then reversed and checked descending.
cat >nb7-large.ache <<'EOF'
fn main() {
    let mut big = []
    let mut s = 123456789
    let mut i = 0
    while i < 1000 {
        s = (s * 1103515245 + 12345) % 2000000000
        push(big, s - 1000000000)
        i += 1
    }
    sort(big)
    print(len(big))
    let mut bad = 0
    let mut sum = 0
    i = 0
    while i < len(big) {
        if i > 0 && big[i] < big[i - 1] { bad += 1 }
        sum += big[i]
        i += 1
    }
    print(bad)
    print(sum)
    print(big[0])
    print(big[1])
    print(big[500])
    print(big[998])
    print(big[999])
    reverse(big)
    bad = 0
    i = 1
    while i < len(big) {
        if big[i] > big[i - 1] { bad += 1 }
        i += 1
    }
    print(bad)
    print(big[0])
    print(big[999])
    let mut narrow = []
    s = 987654321
    i = 0
    while i < 1000 {
        s = (s * 1103515245 + 12345) % 2000000000
        push(narrow, s % 7 - 3)
        i += 1
    }
    sort(narrow)
    bad = 0
    sum = 0
    i = 0
    while i < len(narrow) {
        if i > 0 && narrow[i] < narrow[i - 1] { bad += 1 }
        sum += narrow[i] * (i + 1)
        i += 1
    }
    print(bad)
    print(sum)
    print(narrow[0])
    print(narrow[999])
    let mut asc = []
    let mut desc = []
    i = 0
    while i < 1000 {
        push(asc, i - 500)
        push(desc, 499 - i)
        i += 1
    }
    sort(asc)
    sort(desc)
    bad = 0
    i = 0
    while i < 1000 {
        if asc[i] != i - 500 { bad += 1 }
        if desc[i] != i - 500 { bad += 1 }
        i += 1
    }
    print(bad)
    print(asc[0])
    print(desc[999])
    let mut ws = ["k0"]
    i = 1
    while i < 1000 {
        push(ws, "k" + str((i * 7919) % 1000))
        i += 1
    }
    sort_strings(ws)
    print(len(ws))
    for w in ws { print(w) }
    reverse(ws)
    print(ws[0])
    print(ws[1])
    print(ws[500])
    print(ws[999])
}
EOF
nb_sort_probe nb7-large
echo "PASS native sort/sort_strings/reverse probes against C reference"
# Wrong kinds, immutable or temporary targets, wrong arity and
# void use must reject at compile time: rc 1, no output file,
# empty stdout, the checker's diagnostic.
nb_sort_reject() {
    seed_reject "$1.ache"
}
cat >nb7-rej-sort-strings.ache <<'EOF'
fn main() {
    let mut xs = ["b", "a"]
    sort(xs)
}
EOF
cat >nb7-rej-sortstrings-ints.ache <<'EOF'
fn main() {
    let mut xs = [2, 1]
    sort_strings(xs)
}
EOF
cat >nb7-rej-reverse-string.ache <<'EOF'
fn main() {
    let mut s = "ab"
    reverse(s)
}
EOF
cat >nb7-rej-reverse-int.ache <<'EOF'
fn main() {
    let mut x = 1
    reverse(x)
}
EOF
cat >nb7-rej-sort-map.ache <<'EOF'
fn main() {
    let mut m = map_new()
    sort(m)
}
EOF
cat >nb7-rej-reverse-map.ache <<'EOF'
fn main() {
    let mut m = map_new()
    reverse(m)
}
EOF
cat >nb7-rej-sort-immutable.ache <<'EOF'
fn main() {
    let xs = [2, 1]
    sort(xs)
}
EOF
cat >nb7-rej-sortstrings-immutable.ache <<'EOF'
fn main() {
    let ws = ["b", "a"]
    sort_strings(ws)
}
EOF
cat >nb7-rej-reverse-immutable.ache <<'EOF'
fn main() {
    let xs = [1, 2]
    reverse(xs)
}
EOF
cat >nb7-rej-sort-temporary.ache <<'EOF'
fn main() {
    sort([2, 1])
}
EOF
cat >nb7-rej-reverse-temporary.ache <<'EOF'
fn main() {
    reverse([1, 2])
}
EOF
cat >nb7-rej-sort-arity0.ache <<'EOF'
fn main() {
    sort()
}
EOF
cat >nb7-rej-sort-arity2.ache <<'EOF'
fn main() {
    let mut xs = [2, 1]
    sort(xs, xs)
}
EOF
cat >nb7-rej-reverse-arity2.ache <<'EOF'
fn main() {
    let mut xs = [1, 2]
    reverse(xs, xs)
}
EOF
cat >nb7-rej-sort-void.ache <<'EOF'
fn main() {
    let mut xs = [2, 1]
    print(sort(xs))
}
EOF
cat >nb7-rej-sortstrings-void.ache <<'EOF'
fn main() {
    let mut ws = ["b", "a"]
    print(sort_strings(ws))
}
EOF
cat >nb7-rej-reverse-void.ache <<'EOF'
fn main() {
    let mut xs = [1, 2]
    print(reverse(xs))
}
EOF
cat >nb7-rej-sort-redefine.ache <<'EOF'
fn sort(xs: int) { }
fn main() { }
EOF
for name in nb7-rej-sort-strings nb7-rej-sortstrings-ints \
            nb7-rej-reverse-string nb7-rej-reverse-int \
            nb7-rej-sort-map nb7-rej-reverse-map \
            nb7-rej-sort-immutable nb7-rej-sortstrings-immutable \
            nb7-rej-reverse-immutable nb7-rej-sort-temporary \
            nb7-rej-reverse-temporary nb7-rej-sort-arity0 \
            nb7-rej-sort-arity2 nb7-rej-reverse-arity2 \
            nb7-rej-sort-void nb7-rej-sortstrings-void \
            nb7-rej-reverse-void nb7-rej-sort-redefine; do
    nb_sort_reject "$name"
done
echo "PASS native sort/sort_strings/reverse rejections"
# env_get/env_has and write_file/append_file, differentially
# against the C backend. The environment is controlled exactly
# (env -i plus named variables) for both binaries: a set value,
# a present-but-empty value, a missing name, the empty name,
# and names containing '=', which getenv matches against
# entries like "A=B=val" exactly as the native scan must.
cat >nb8-env.ache <<'EOF'
fn main() {
    print("[" + env_get("NB8_A") + "]")
    print(env_has("NB8_A"))
    print(len(env_get("NB8_EMPTY")))
    print(env_has("NB8_EMPTY"))
    print(len(env_get("NB8_MISSING")))
    print(env_has("NB8_MISSING"))
    print(len(env_get("")))
    print(env_has(""))
    print("[" + env_get("A=B") + "]")
    print(env_has("A=B"))
    print("[" + env_get("A") + "]")
    print("[" + env_get("=x") + "]")
    print(env_has("="))
    print(env_has("PATH"))
    print(env_get("NB8_A") + env_get("NB8_A"))
}
EOF
timeout 30 env -i PATH=/none ./N3 build nb8-env.ache -o nb8-env.bin
"$tmp/seed" emit-c nb8-env.ache >nb8-env.c
cc -O1 nb8-env.c -o nb8-env.ref
for nb8_env in controlled bare; do
    nb8_status=0
    nb8_ref_status=0
    if [[ $nb8_env == controlled ]]; then
        timeout 30 env -i PATH=/none NB8_A=hello NB8_EMPTY= \
            'A=B=val' '=x=eq' ./nb8-env.bin \
            >"$tmp/actual.out" 2>"$tmp/actual.err" || nb8_status=$?
        timeout 30 env -i PATH=/none NB8_A=hello NB8_EMPTY= \
            'A=B=val' '=x=eq' ./nb8-env.ref \
            >"$tmp/reference.out" 2>"$tmp/reference.err" \
            || nb8_ref_status=$?
    else
        timeout 30 env -i ./nb8-env.bin \
            >"$tmp/actual.out" 2>"$tmp/actual.err" || nb8_status=$?
        timeout 30 env -i ./nb8-env.ref \
            >"$tmp/reference.out" 2>"$tmp/reference.err" \
            || nb8_ref_status=$?
    fi
    [[ $nb8_status == "$nb8_ref_status" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
done
echo "PASS native env_get/env_has against C reference"
# write_file truncates an existing file (unlike write_bytes'
# O_EXCL), append_file appends and creates; /dev/stdout and
# /dev/stderr write the streams, /dev/stdin is refused, and a
# missing directory, a directory path, /dev/full and the empty
# path are false, never a trap. Twin directories, then compare
# stdout, stderr, exit code, resulting files and created mode.
cat >nb8-file.ache <<'EOF'
fn main() {
    print(write_file("nb8-a.txt", "hello"))
    print(read_file("nb8-a.txt"))
    print(write_file("nb8-a.txt", "x"))
    print(read_file("nb8-a.txt"))
    print(append_file("nb8-a.txt", "yz"))
    print(read_file("nb8-a.txt"))
    print(append_file("nb8-new.txt", "born-append"))
    print(read_file("nb8-new.txt"))
    print(write_file("nb8-a.txt", ""))
    print(len(read_file("nb8-a.txt")))
    print(append_file("nb8-a.txt", "again"))
    print(read_file("nb8-a.txt"))
    print(write_file("no-dir/x.txt", "x"))
    print(append_file("no-dir/x.txt", "x"))
    print(write_file("sub", "x"))
    print(append_file("sub", "x"))
    print(write_file("/dev/full", "data"))
    print(append_file("/dev/full", "data"))
    print(write_file("/dev/full", ""))
    print(write_file("/dev/stdin", "x"))
    print(append_file("/dev/stdin", "x"))
    print(write_file("/dev/stdout", "to-stdout"))
    print(append_file("/dev/stdout", "append-stdout"))
    print(write_file("/dev/stderr", "to-stderr"))
    print(append_file("/dev/stderr", "append-stderr"))
    print(write_file("", "x"))
    print(append_file("", "x"))
}
EOF
timeout 30 env -i PATH=/none ./N3 build nb8-file.ache -o nb8-file.bin
"$tmp/seed" emit-c nb8-file.ache >nb8-file.c
cc -O1 nb8-file.c -o nb8-file.ref
mkdir nb8native nb8ref
cp nb8-file.bin nb8native/
cp nb8-file.ref nb8ref/
mkdir nb8native/sub nb8ref/sub
printf 'pre-existing longer content' >nb8native/nb8-a.txt
printf 'pre-existing longer content' >nb8ref/nb8-a.txt
nb8_status=0
(cd nb8native && timeout 30 env -i PATH=/none ./nb8-file.bin) \
    >"$tmp/actual.out" 2>"$tmp/actual.err" || nb8_status=$?
nb8_ref_status=0
(cd nb8ref && timeout 30 env -i PATH=/none ./nb8-file.ref) \
    >"$tmp/reference.out" 2>"$tmp/reference.err" || nb8_ref_status=$?
[[ $nb8_status == "$nb8_ref_status" ]]
cmp "$tmp/reference.out" "$tmp/actual.out"
cmp "$tmp/reference.err" "$tmp/actual.err"
diff -r nb8ref nb8native -x 'nb8-file.*'
[[ $(stat -c %a nb8native/nb8-new.txt) == \
   $(stat -c %a nb8ref/nb8-new.txt) ]]
echo "PASS native write_file/append_file against C reference"
# Wrong arity or argument kinds reject at compile time: rc 1,
# no output file, empty stdout, the checker's diagnostic.
nb8_reject() {
    seed_reject "$1.ache"
}
printf 'fn main() { print(env_get(1)) }\n' >nb8-rej-env-get-int.ache
printf 'fn main() { print(env_has()) }\n' >nb8-rej-env-has-arity.ache
printf 'fn main() { print(env_get("A", "B")) }\n' \
    >nb8-rej-env-get-arity.ache
printf 'fn main() { print(write_file("x", 1)) }\n' \
    >nb8-rej-write-int.ache
printf 'fn main() { print(append_file(1, "x")) }\n' \
    >nb8-rej-append-int.ache
printf 'fn main() { print(write_file("x")) }\n' \
    >nb8-rej-write-arity.ache
printf 'fn main() { print(append_file("x", "y", "z")) }\n' \
    >nb8-rej-append-arity.ache
for name in nb8-rej-env-get-int nb8-rej-env-has-arity \
            nb8-rej-env-get-arity nb8-rej-write-int \
            nb8-rej-append-int nb8-rej-write-arity \
            nb8-rej-append-arity; do
    nb8_reject "$name"
done
echo "PASS native env/write rejections"
# Directory and byte-array builtins against the C backend.
# list_dir runs in twin directories (the fsprobe shape):
# dotfiles, a subdirectory, symlinks to a directory, a file
# and nothing, a name past "z" in unsigned byte order, and
# 300 entries created in reverse order, so the sorted output
# must match qsort byte for byte. mkdir is probed for
# success, an existing directory, an existing file and a
# missing parent, and the created mode must match under the
# same umask.
cat >nb9-dir.ache <<'EOF'
fn main() {
    print(is_dir("d"))
    print(is_dir("d/a.txt"))
    print(is_dir("nope"))
    print(is_dir("."))
    print(is_dir("d/linkdir"))
    print(is_dir("d/linkfile"))
    print(is_dir("d/broken"))
    let here = list_dir(".")
    print(len(here))
    for n in here { print(n) }
    print(len(list_dir("d/")))
    let mut names = list_dir("d")
    print(len(names))
    for n in names { print(n) }
    push(names, "zzz")
    print(len(names))
    print(names[len(names) - 1])
    print(mkdir("d/newdir"))
    print(is_dir("d/newdir"))
    print(mkdir("d/newdir"))
    print(mkdir("d/a.txt"))
    print(mkdir("nope/sub"))
    print(len(list_dir("d/newdir")))
    let many = list_dir("many")
    print(len(many))
    print(many[0])
    print(many[len(many) - 1])
    for n in many { print(n) }
}
EOF
timeout 30 env -i PATH=/none ./N3 build nb9-dir.ache -o nb9-dir.bin
"$tmp/seed" emit-c nb9-dir.ache >nb9-dir.c
cc -O1 nb9-dir.c -o nb9-dir.ref
nb9_setup() {
    mkdir -p "$1/d/sub" "$1/many"
    : >"$1/d/a.txt"
    : >"$1/d/B.txt"
    : >"$1/d/.hidden"
    : >"$1/d/z"
    local nb9_utf
    nb9_utf=$(printf '\303\251.txt')
    : >"$1/d/$nb9_utf"
    ln -s sub "$1/d/linkdir"
    ln -s a.txt "$1/d/linkfile"
    ln -s nope "$1/d/broken"
    local i
    for i in $(seq 299 -1 0); do
        printf -v nb9_name 'f%03d' "$i"
        : >"$1/many/$nb9_name"
    done
}
mkdir nb9-native nb9-ref
nb9_setup nb9-native
nb9_setup nb9-ref
cp nb9-dir.bin nb9-native/prog
cp nb9-dir.ref nb9-ref/prog
status=0
(cd nb9-native && timeout 30 env -i PATH=/none ./prog) \
    >"$tmp/actual.out" 2>"$tmp/actual.err" || status=$?
[[ $status == 0 ]]
status=0
(cd nb9-ref && timeout 30 env -i PATH=/none ./prog) \
    >"$tmp/reference.out" 2>"$tmp/reference.err" || status=$?
[[ $status == 0 ]]
cmp "$tmp/reference.out" "$tmp/actual.out"
cmp "$tmp/reference.err" "$tmp/actual.err"
[[ $(stat -c %a nb9-native/d/newdir) == \
   $(stat -c %a nb9-ref/d/newdir) ]]
echo "PASS native list_dir/is_dir/mkdir against C reference"
# A missing directory, a regular file and the empty path all
# trap like the C backend: the exact message with the path,
# exit 2, and output before the trap still delivered.
cat >nb9-open.ache <<'EOF'
fn main() {
    print("before")
    let names = list_dir(arg(1))
    print(len(names))
}
EOF
timeout 30 env -i PATH=/none ./N3 build nb9-open.ache -o nb9-open.bin
"$tmp/seed" emit-c nb9-open.ache >nb9-open.c
cc -O1 nb9-open.c -o nb9-open.ref
for nb9_arg in nope d/a.txt ""; do
    status=0
    (cd nb9-native && timeout 30 env -i PATH=/none \
        ../nb9-open.bin "$nb9_arg") \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || status=$?
    [[ $status == 2 ]]
    status=0
    (cd nb9-ref && timeout 30 env -i PATH=/none \
        ../nb9-open.ref "$nb9_arg") \
        >"$tmp/reference.out" 2>"$tmp/reference.err" || status=$?
    [[ $status == 2 ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
    printf 'cannot open directory %s\n' "$nb9_arg" | \
        cmp - "$tmp/actual.err"
    printf 'before\n' | cmp - "$tmp/actual.out"
done
echo "PASS native list_dir open trap against C reference"
# to_bytes/from_bytes roundtrip, including the empty string,
# bytes past 127, a mutated array, a global initializer and
# every value 1..255 in both directions.
nb9_probe() {
    local name=$1
    timeout 30 env -i PATH=/none ./N3 build "$name.ache" -o "$name.bin"
    "$tmp/seed" emit-c "$name.ache" >"$name.c"
    cc -O1 "$name.c" -o "$name.ref"
    probe_status=0
    timeout 30 env -i PATH=/none "./$name.bin" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || probe_status=$?
    probe_ref_status=0
    timeout 30 env -i PATH=/none "./$name.ref" \
        >"$tmp/reference.out" 2>"$tmp/reference.err" || probe_ref_status=$?
    [[ $probe_status == "$probe_ref_status" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
}
cat >nb9-bytes.ache <<'EOF'
let mut g = to_bytes("hi")
fn main() {
    print(len(g))
    print(g[0])
    print(from_bytes(g))
    let b = to_bytes("Hello")
    print(len(b))
    let mut sum = 0
    for v in b { sum += v }
    print(sum)
    print(b[0])
    print(b[4])
    print(from_bytes(b))
    print(len(to_bytes("")))
    print(len(from_bytes(to_bytes(""))))
    let hi = to_bytes(chr(195) + chr(169))
    print(len(hi))
    print(hi[0])
    print(hi[1])
    print(from_bytes(hi))
    print(from_bytes([255, 1, 65]))
    let mut c = [72, 105]
    push(c, 33)
    print(from_bytes(c))
    let mut all = []
    let mut i = 1
    while i <= 255 { push(all, i) i += 1 }
    let s = from_bytes(all)
    let back = to_bytes(s)
    print(len(s))
    print(len(back))
    print(back[0])
    print(back[254])
    let mut bad = 0
    i = 0
    while i < 255 {
        if back[i] != i + 1 { bad += 1 }
        i += 1
    }
    print(bad)
}
EOF
nb9_probe nb9-bytes
[[ $probe_status == 0 ]]
echo "PASS native to_bytes/from_bytes against C reference"
# from_bytes traps on a value outside 1..255, after a valid
# prefix, with the C backend's exact message and exit 1.
for nb9_v in 0 256 -1 1000000; do
    cat >nb9-trap.ache <<EOF
fn main() {
    print("before")
    print(from_bytes([65, $nb9_v]))
    print("after")
}
EOF
    nb9_probe nb9-trap
    [[ $probe_status == 1 ]]
    printf 'from_bytes: byte out of range\n' | cmp - "$tmp/actual.err"
    printf 'before\n' | cmp - "$tmp/actual.out"
done
echo "PASS native from_bytes range trap against C reference"
# Wrong kinds and arities reject at compile time: rc 1, no
# output file, as do declarations taking a builtin's name.
nb9_reject() {
    seed_reject "$1.ache"
}
cat >nb9-rej-list-int.ache <<'EOF'
fn main() {
    print(len(list_dir(1)))
}
EOF
cat >nb9-rej-list-arity.ache <<'EOF'
fn main() {
    print(len(list_dir()))
}
EOF
cat >nb9-rej-list-arity2.ache <<'EOF'
fn main() {
    print(len(list_dir("d", "d")))
}
EOF
cat >nb9-rej-isdir-int.ache <<'EOF'
fn main() {
    print(is_dir(1))
}
EOF
cat >nb9-rej-mkdir-arity.ache <<'EOF'
fn main() {
    print(mkdir())
}
EOF
cat >nb9-rej-tobytes-array.ache <<'EOF'
fn main() {
    print(len(to_bytes([1])))
}
EOF
cat >nb9-rej-frombytes-string.ache <<'EOF'
fn main() {
    print(from_bytes("hi"))
}
EOF
cat >nb9-rej-frombytes-strings.ache <<'EOF'
fn main() {
    print(from_bytes(["a"]))
}
EOF
cat >nb9-rej-reserved.ache <<'EOF'
fn mkdir(p: string) -> bool {
    return true
}
fn main() {
    print(mkdir("d"))
}
EOF
for name in nb9-rej-list-int nb9-rej-list-arity \
            nb9-rej-list-arity2 nb9-rej-isdir-int \
            nb9-rej-mkdir-arity nb9-rej-tobytes-array \
            nb9-rej-frombytes-string nb9-rej-frombytes-strings \
            nb9-rej-reserved; do
    nb9_reject "$name"
done
echo "PASS native directory/byte rejections"
# Stdin builtins: read_line and read_stdin share one buffered
# reader, so identical stdin bytes fed to the native binary and
# the seed C reference must produce identical stdout, stderr and
# exit status, including interleaving the two, a partial final
# line, empty input, NUL traps, lines far past the reader's
# chunk size, and allocation churn between reads (the reader
# state must survive arena growth). A closed stdin is the read
# error trap, exit 2, for both.
nb10_probe() {
    local name=$1
    timeout 30 env -i PATH=/none ./N3 build "$name.ache" -o "$name.bin"
    "$tmp/seed" emit-c "$name.ache" >"$name.c"
    cc -O1 "$name.c" -o "$name.ref"
}
nb10_case() {
    local name=$1
    nb10_status=0
    timeout 30 env -i PATH=/none "./$name.bin" \
        <"$tmp/nb10.in" >"$tmp/actual.out" 2>"$tmp/actual.err" \
        || nb10_status=$?
    nb10_ref_status=0
    timeout 30 env -i PATH=/none "./$name.ref" \
        <"$tmp/nb10.in" >"$tmp/reference.out" 2>"$tmp/reference.err" \
        || nb10_ref_status=$?
    [[ $nb10_status == "$nb10_ref_status" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
}
cat >nb10-line.ache <<'EOF'
fn main() {
    let a = read_line()
    print("a=[" + a + "] len=" + str(len(a)))
    let b = read_line()
    print("b=[" + b + "] len=" + str(len(b)))
    print("c len=" + str(len(read_line())))
}
EOF
cat >nb10-mix.ache <<'EOF'
fn main() {
    print("first=[" + read_line() + "]")
    let rest = read_stdin()
    print("rest=[" + rest + "] len=" + str(len(rest)))
    print("after len=" + str(len(read_line())))
    print("again len=" + str(len(read_stdin())))
}
EOF
cat >nb10-all.ache <<'EOF'
fn main() {
    let s = read_stdin()
    print("all=[" + s + "] len=" + str(len(s)))
    print("after len=" + str(len(read_line())))
}
EOF
cat >nb10-churn.ache <<'EOF'
fn main() {
    print("a=[" + read_line() + "]")
    let mut xs = []
    let mut i = 0
    while i < 400000 {
        push(xs, i)
        i += 1
    }
    print(xs[399999])
    print("b=[" + read_line() + "]")
    print("rest=[" + read_stdin() + "]")
}
EOF
cat >nb10-global.ache <<'EOF'
let g = read_line()
fn main() {
    print("g=[" + g + "]")
    print("next=[" + read_line() + "]")
}
EOF
for name in nb10-line nb10-mix nb10-all nb10-churn nb10-global; do
    nb10_probe "$name"
done
printf 'one\ntwo\n' >"$tmp/nb10.in"
nb10_case nb10-line
printf 'one\ntwo' >"$tmp/nb10.in"
nb10_case nb10-line
printf '' >"$tmp/nb10.in"
nb10_case nb10-line
nb10_case nb10-all
nb10_case nb10-mix
printf '\n\n' >"$tmp/nb10.in"
nb10_case nb10-line
printf 'first\nrest1\nrest2' >"$tmp/nb10.in"
nb10_case nb10-mix
printf 'only\n' >"$tmp/nb10.in"
nb10_case nb10-mix
printf 'a\nb\nc' >"$tmp/nb10.in"
nb10_case nb10-all
printf 'first\nsecond\nthird\n' >"$tmp/nb10.in"
nb10_case nb10-churn
printf 'glob\nsecond\n' >"$tmp/nb10.in"
nb10_case nb10-global
# A NUL past a newline traps on the read_line that reaches it,
# after the first line has printed; in read_stdin any NUL traps.
printf 'ok\nbad\0x\n' >"$tmp/nb10.in"
nb10_case nb10-line
[[ $nb10_status == 1 ]]
printf 'read_line: NUL byte in input\n' | cmp - "$tmp/actual.err"
printf 'ok\n\0rest\n' >"$tmp/nb10.in"
nb10_case nb10-line
[[ $nb10_status == 1 ]]
printf 'a\0b' >"$tmp/nb10.in"
nb10_case nb10-all
[[ $nb10_status == 1 ]]
printf 'read_stdin: NUL byte in input\n' | cmp - "$tmp/actual.err"
# Lines and remainders far past the 8 KiB reader chunk, and a
# newline landing on the chunk boundary.
awk 'BEGIN { for (i = 0; i < 70000; i++) printf "x"; printf "\nrest\n" }' \
    >"$tmp/nb10.in"
nb10_case nb10-line
awk 'BEGIN { for (i = 0; i < 70000; i++) printf "x";
             printf "\n";
             for (i = 0; i < 70000; i++) printf "q" }' >"$tmp/nb10.in"
nb10_case nb10-mix
awk 'BEGIN { for (i = 0; i < 8191; i++) printf "y"; printf "\nend\n" }' \
    >"$tmp/nb10.in"
nb10_case nb10-line
awk 'BEGIN { for (i = 0; i < 8192; i++) printf "y"; printf "\nend\n" }' \
    >"$tmp/nb10.in"
nb10_case nb10-line
# Closed stdin: the read error trap, exact message, exit 2.
nb10_closed() {
    local name=$1
    local message=$2
    nb10_status=0
    timeout 30 env -i PATH=/none "./$name.bin" \
        <&- >"$tmp/actual.out" 2>"$tmp/actual.err" || nb10_status=$?
    nb10_ref_status=0
    timeout 30 env -i PATH=/none "./$name.ref" \
        <&- >"$tmp/reference.out" 2>"$tmp/reference.err" \
        || nb10_ref_status=$?
    [[ $nb10_status == 2 && $nb10_ref_status == 2 ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
    printf '%s\n' "$message" | cmp - "$tmp/actual.err"
}
nb10_closed nb10-line 'read_line: cannot read stdin'
nb10_closed nb10-all 'read_stdin: cannot read stdin'
echo "PASS native stdin probes against C reference"
# read_line/read_stdin arity rejects before lowering, with no
# output file, like every other builtin.
nb_stdin_reject() {
    printf '%s
' "$1" >nb-stdin-reject.ache
    seed_reject nb-stdin-reject.ache
}
nb_stdin_reject 'fn main() { print(read_line(1)) }' \
    'arity read_line'
nb_stdin_reject 'fn main() { print(read_stdin("x")) }' \
    'arity read_stdin'
echo "PASS native stdin arity rejections"
# Bool-returning builtins are kind bool, not int: usable as an
# if condition and a bool return value, and the void builtins
# reject in value position. Differential against the C backend
# for the positive shapes.
cat >nb-boolvoid.ache <<'EOF'
fn has_env() -> bool {
    return env_has("PATH")
}
fn starts() -> bool {
    return starts_with("hello", "he")
}
fn main() {
    if starts() && has_env() && is_alpha(65) && is_space(32) &&
       ends_with("hello", "lo") {
        print(1)
    } else {
        print(0)
    }
    if write_file("nb-boolvoid.txt", "x") && is_dir(".") &&
       append_file("nb-boolvoid.txt", "y") {
        print(read_file("nb-boolvoid.txt"))
    }
    let mut a = [3, 1, 2]
    sort(a)
    reverse(a)
    truncate(a, 2)
    swap(a, 0, 1)
    let mut ws = ["b", "a"]
    sort_strings(ws)
    print(ws[0])
    sleep_ms(0)
    print(a[0])
    print(a[1])
}
EOF
nb_str1_probe nb-boolvoid
for src in 'fn main() { let mut a = [1] print(sort(a)) }' \
           'fn main() { let mut a = [1] print(reverse(a)) }' \
           'fn main() { let mut a = [1] print(truncate(a, 0)) }' \
           'fn main() { let mut a = [1] print(swap(a, 0, 0)) }' \
           'fn main() { let mut a = ["x"] print(sort_strings(a)) }' \
           'fn main() { print(starts_with("a", "a") + 1) }' \
           'fn main() { if env_has("PATH") + 1 { print(1) } }'; do
    printf '%s\n' "$src" >nb-boolvoid-reject.ache
    seed_reject nb-boolvoid-reject.ache
done
echo "PASS native bool/void builtin positions"
# The last eleven reserved builtins: gcd/lcm, is_lower/is_upper,
# to_int/to_float, parse_int_or/parse_float_or and map_get_or
# differentially against the C backend, traps included.
cat >nb100-pure.ache <<'EOF'
fn main() {
    print(gcd(12, 18))
    print(gcd(-12, 18))
    print(gcd(0, 0))
    print(gcd(0, -5))
    print(gcd(-9223372036854775807 - 1, 2))
    print(lcm(4, 6))
    print(lcm(-4, 6))
    print(lcm(0, 9))
    print(lcm(21, 6))
    print(lcm(1, -9223372036854775807))
    if is_lower(97) && is_lower(122) && !is_lower(96) &&
       !is_lower(123) && !is_lower(65) && !is_lower(-1) {
        print(1)
    } else { print(0) }
    if is_upper(65) && is_upper(90) && !is_upper(64) &&
       !is_upper(91) && !is_upper(97) && !is_upper(1000000) {
        print(1)
    } else { print(0) }
    print(to_int(3.99))
    print(to_int(-3.99))
    print(to_int(-0.5))
    print(to_int(-9223372036854775808.0))
    print(to_float(3))
    print(to_float(-1))
    print(to_float(9007199254740993))
    print(parse_int_or(" 42 ", 7))
    print(parse_int_or("+42", 7))
    print(parse_int_or("42x", 7))
    print(parse_int_or("", 7))
    print(parse_int_or("-", 7))
    print(parse_int_or("0x10", 7))
    print(parse_int_or("99999999999999999999", 7))
    print(parse_int_or("-9223372036854775808", 7))
    print(parse_float_or("1.5", 9.5))
    print(parse_float_or("junk", 9.5))
    print(parse_float_or("nan", 9.5))
    print(parse_float_or("inf", 9.5))
    print(parse_float_or("-inf", 9.5))
    print(parse_float_or("1e", 9.5))
    print(parse_float_or(".", 9.5))
    print(parse_float_or(" 2.5 ", 9.5))
    print(parse_float_or("1e999", 9.5))
    let mut m = map_new()
    map_set(m, "a", 5)
    print(map_get_or(m, "a", 9))
    print(map_get_or(m, "b", 9))
    map_set(m, "b", map_get_or(m, "b", 0) + 1)
    print(map_get_or(m, "b", 9))
}
EOF
run_probe nb100-pure
for expr in 'gcd(-9223372036854775807 - 1, 0)' \
            'lcm(-9223372036854775807 - 1, 1)' \
            'lcm(9223372036854775807, 2)' \
            'to_int(parse_float("nan"))' \
            'to_int(parse_float("inf"))' \
            'to_int(9223372036854775808.0)'; do
    printf 'fn main() { print(%s) }\n' "$expr" >nb100-trap.ache
    run_probe nb100-trap 1
done
echo "PASS native gcd/lcm/case/convert/parse-or/map_get_or probes"
# mkdir_all and copy_file mutate the filesystem, so native and
# reference run in twin directories and the trees are compared,
# permission bits included.
cat >nb100-fs.ache <<'EOF'
fn main() {
    print(mkdir_all("x/y/z"))
    print(mkdir_all("x/y/z"))
    print(mkdir_all("x/y/"))
    print(mkdir_all(""))
    print(mkdir_all("."))
    print(mkdir_all("src.txt/sub"))
    print(mkdir_all("linkdir/deep"))
    print(copy_file("src.txt", "new.txt"))
    print(copy_file("src.txt", "exist.txt"))
    print(copy_file("src.txt", "src.txt"))
    print(copy_file("src.txt", "hard.txt"))
    print(copy_file("link.txt", "via-link.txt"))
    print(copy_file("src.txt", "linkdst.txt"))
    print(copy_file("missing.txt", "no.txt"))
    print(copy_file("x", "dir-copy.txt"))
    print(copy_file("src.txt", "x"))
    print(copy_file("src.txt", "/dev/stdout"))
    print(copy_file("/dev/stdin", "stdin-copy.txt"))
    print(file_size("exist.txt"))
}
EOF
timeout 30 env -i PATH=/none ./N3 build nb100-fs.ache -o nb100-fs.bin
"$tmp/seed" emit-c nb100-fs.ache >nb100-fs.c
cc -O1 nb100-fs.c -o nb100-fs.ref
nb100_setup() {
    printf 'a\0b\n' >"$1/src.txt"
    chmod 640 "$1/src.txt"
    printf 'old' >"$1/exist.txt"
    chmod 600 "$1/exist.txt"
    printf 'target' >"$1/target.txt"
    chmod 644 "$1/target.txt"
    ln -s src.txt "$1/link.txt"
    ln -s target.txt "$1/linkdst.txt"
    ln "$1/src.txt" "$1/hard.txt"
    mkdir "$1/realdir"
    ln -s realdir "$1/linkdir"
}
mkdir nb100-native nb100-ref
nb100_setup nb100-native
nb100_setup nb100-ref
cp nb100-fs.bin nb100-native/prog
cp nb100-fs.ref nb100-ref/prog
status=0
(cd nb100-native && timeout 30 env -i PATH=/none ./prog) \
    >"$tmp/actual.out" 2>"$tmp/actual.err" || status=$?
[[ $status == 0 ]]
status=0
(cd nb100-ref && timeout 30 env -i PATH=/none ./prog) \
    >"$tmp/reference.out" 2>"$tmp/reference.err" || status=$?
[[ $status == 0 ]]
cmp "$tmp/reference.out" "$tmp/actual.out"
cmp "$tmp/reference.err" "$tmp/actual.err"
for f in src.txt new.txt exist.txt via-link.txt target.txt; do
    cmp "nb100-native/$f" "nb100-ref/$f"
    [[ $(stat -c %a "nb100-native/$f") == \
       $(stat -c %a "nb100-ref/$f") ]]
done
[[ $(stat -c %a nb100-native/new.txt) == 640 ]]
[[ $(stat -c %a nb100-native/exist.txt) == 600 ]]
[[ -d nb100-native/x/y/z && -d nb100-native/realdir/deep ]]
[[ ! -e nb100-native/no.txt && ! -e nb100-native/dir-copy.txt ]]
echo "PASS native mkdir_all/copy_file against C reference"
for src in 'fn main() { print(gcd(1)) }' \
           'fn main() { print(lcm(1, 2, 3)) }' \
           'fn main() { print(is_lower("a")) }' \
           'fn main() { print(to_int(1)) }' \
           'fn main() { print(to_float(1.5)) }' \
           'fn main() { print(parse_int_or("1")) }' \
           'fn main() { print(parse_float_or("1", 2)) }' \
           'fn main() { print(mkdir_all(1)) }' \
           'fn main() { print(copy_file("a")) }'; do
    printf '%s\n' "$src" >nb100-reject.ache
    seed_reject nb100-reject.ache
done
echo "PASS native last-eleven arity/kind rejections"
# Coverage: reserved builtin names against the dispatch arms in
# call_native (split/join keep their restricted compiler forms),
# extracted from the source under test. Every reserved builtin
# is dispatched by the native backend; the undispatched set is
# pinned empty so a future builtin cannot slip in silently.
awk '/let names = \["print", "len"/{on=1} on{print} \
     on && /for n in names/{exit}' \
    "$root/compiler/check.ache" \
    | grep -o '"[a-z_]*"' | tr -d '"' | sort -u >"$tmp/reserved.txt"
awk '/^fn call_native/{on=1} /^\/\/ Bits of a float literal/{on=0} on' \
    "$root/compiler/native/lower.ache" \
    | grep -o 'name == "[a-z_]*"' | sed 's/name == "//;s/"//' \
    | sort -u >"$tmp/dispatch.txt"
[[ $(wc -l <"$tmp/reserved.txt") == 123 ]]
[[ $(wc -l <"$tmp/dispatch.txt") == 123 ]]
comm -23 "$tmp/reserved.txt" "$tmp/dispatch.txt" >"$tmp/undispatched.txt"
: >"$tmp/undispatched.expected"
cmp "$tmp/undispatched.expected" "$tmp/undispatched.txt"
[[ -z $(comm -13 "$tmp/reserved.txt" "$tmp/dispatch.txt") ]]
echo "PASS native builtin coverage: 123 of 123 reserved names dispatched"
# The final twelve reserved builtins, differentially against
# the C backend: trim sides, strip affixes, split_once pair,
# lines, map_values, round/trunc; read_bytes/remove_dir in
# twin directories below.
cat >nb112-pure.ache <<'EOF'
let mut cur = split("", ",")
fn show() {
    print(len(cur))
    let mut i = 0
    while i < len(cur) { print("[" + cur[i] + "]") i += 1 }
}
fn main() {
    print("[" + trim_start("  ab  ") + "]")
    print("[" + trim_end("  ab  ") + "]")
    print("[" + trim_start("") + "]")
    print("[" + trim_end("\t\r\n") + "]")
    print(strip_prefix("foobar", "foo"))
    print(strip_prefix("foobar", "bar"))
    print(strip_prefix("foo", "foobar"))
    print("[" + strip_prefix("foo", "") + "]")
    print("[" + strip_prefix("foo", "foo") + "]")
    print(strip_suffix("foobar", "bar"))
    print(strip_suffix("foobar", "foo"))
    print("[" + strip_suffix("foo", "foo") + "]")
    cur = split_once("a=b=c", "=")
    show()
    cur = split_once("abc", "=")
    show()
    cur = split_once("=abc", "=")
    show()
    cur = split_once("abc", "")
    show()
    cur = rsplit_once("a=b=c", "=")
    show()
    cur = rsplit_once("abc", "")
    show()
    cur = lines("a\nb\n")
    show()
    cur = lines("a\r\nb\r\n")
    show()
    cur = lines("")
    show()
    cur = lines("\n")
    show()
    cur = lines("a\rb\n")
    show()
    cur = lines("a\n\nb")
    show()
    let mut m = map_new()
    map_set(m, "b", 2)
    map_set(m, "a", 1)
    map_set(m, "c", 3)
    let vs = map_values(m)
    print(len(vs))
    print(vs[0] + vs[1] * 10 + vs[2] * 100)
    print(len(map_values(map_new())))
    print(str_float(trunc(2.75)))
    print(str_float(trunc(-2.75)))
    print(str_float(trunc(-0.5)))
    print(str_float(round(2.5)))
    print(str_float(round(-2.5)))
    print(str_float(round(2.4)))
    print(str_float(round(-0.4)))
    print(str_float(round(0.5)))
    print(str_float(round(4503599627370496.0)))
    print(str_float(round(parse_float("inf"))))
    print(str_float(trunc(parse_float("nan"))))
}
EOF
run_probe nb112-pure
cat >nb112-fs.ache <<'EOF'
fn main() {
    let bs = read_bytes("data.bin")
    print(len(bs))
    let mut i = 0
    let mut sum = 0
    while i < len(bs) { sum += bs[i] * (i + 1) i += 1 }
    print(sum)
    print(len(read_bytes("empty.bin")))
    print(mkdir("d1"))
    print(remove_dir("d1"))
    print(remove_dir("d1"))
    print(write_file("f.txt", "x"))
    print(remove_dir("f.txt"))
}
EOF
timeout 30 env -i PATH=/none ./N3 build nb112-fs.ache -o nb112-fs.bin
"$tmp/seed" emit-c nb112-fs.ache >nb112-fs.c
cc -O1 nb112-fs.c -o nb112-fs.ref
mkdir nb112-native nb112-ref
for d in nb112-native nb112-ref; do
    printf 'A\0B\xff\n' >"$d/data.bin"
    : >"$d/empty.bin"
done
cp nb112-fs.bin nb112-native/prog
cp nb112-fs.ref nb112-ref/prog
(cd nb112-native && timeout 30 env -i PATH=/none ./prog) \
    >"$tmp/actual.out" 2>"$tmp/actual.err"
(cd nb112-ref && timeout 30 env -i PATH=/none ./prog) \
    >"$tmp/reference.out" 2>"$tmp/reference.err"
cmp "$tmp/reference.out" "$tmp/actual.out"
cmp "$tmp/reference.err" "$tmp/actual.err"
[[ ! -e nb112-native/d1 && ! -e nb112-ref/d1 ]]
for src in 'fn main() { print(lines(1)) }' \
           'fn main() { print(trim_start("a", "b")) }' \
           'fn main() { print(strip_prefix("a")) }' \
           'fn main() { print(split_once("a", 1)) }' \
           'fn main() { print(map_values(1)) }' \
           'fn main() { print(read_bytes(1)) }' \
           'fn main() { print(remove_dir(1)) }' \
           'fn main() { print(round(1)) }' \
           'fn main() { print(trunc("x")) }'; do
    printf '%s\n' "$src" >nb112-reject.ache
    seed_reject nb112-reject.ache
done
echo "PASS native final-twelve builtin probes"
# The last six reserved builtins, differentially against the C
# backend: capitalize, clamp, is_alnum, map_remove, pow_int and
# signum, including float clamp/signum and a map_remove cluster
# large enough to force probe-chain slides.
cat >nb123-pure.ache <<'EOF'
fn main() {
    print(capitalize("hello"))
    print(capitalize("Hello"))
    print(capitalize(""))
    print(capitalize("9lives"))
    print(capitalize("aBC"))
    print(clamp(5, 1, 10))
    print(clamp(-5, 1, 10))
    print(clamp(50, 1, 10))
    print(clamp(3, 3, 3))
    print(str_float(clamp(2.5, 0.0, 2.0)))
    print(str_float(clamp(-1.5, 0.0, 2.0)))
    print(str_float(clamp(parse_float("nan"), 0.0, 2.0)))
    print(str_float(clamp(1.0, parse_float("nan"), 2.0)))
    print(is_alnum(48))
    print(is_alnum(57))
    print(is_alnum(65))
    print(is_alnum(90))
    print(is_alnum(97))
    print(is_alnum(122))
    print(is_alnum(47))
    print(is_alnum(58))
    print(is_alnum(64))
    print(is_alnum(91))
    print(is_alnum(96))
    print(is_alnum(123))
    print(is_alnum(-1))
    print(is_alnum(256))
    print(pow_int(2, 10))
    print(pow_int(2, 0))
    print(pow_int(0, 0))
    print(pow_int(0, 5))
    print(pow_int(-3, 3))
    print(pow_int(-3, 4))
    print(pow_int(1, 1000000))
    print(pow_int(-1, 999999))
    print(pow_int(3037000499, 2))
    print(signum(42))
    print(signum(-42))
    print(signum(0))
    print(signum(2.5))
    print(signum(-2.5))
    print(signum(0.0))
    print(signum(-0.0))
    print(signum(parse_float("inf")))
    print(signum(parse_float("-inf")))
    let mut m = map_new()
    let mut i = 0
    while i < 200 {
        map_set(m, "k" + str(i), i * 3)
        i += 1
    }
    print(map_len(m))
    print(map_remove(m, "k0"))
    print(map_remove(m, "k0"))
    print(map_remove(m, "nope"))
    i = 0
    let mut removed = 0
    while i < 200 {
        if i % 2 == 0 {
            if map_remove(m, "k" + str(i)) { removed += 1 }
        }
        i += 1
    }
    print(removed)
    print(map_len(m))
    i = 1
    let mut sum = 0
    while i < 200 {
        sum += map_get(m, "k" + str(i))
        i += 2
    }
    print(sum)
    print(map_has(m, "k2"))
    print(map_has(m, "k3"))
    map_set(m, "k2", 777)
    print(map_get(m, "k2"))
    print(map_len(m))
}
EOF
run_probe nb123-pure
cat >nb123-clamp-trap.ache <<'EOF'
fn main() { print(clamp(1, 5, 2)) }
EOF
run_probe nb123-clamp-trap 1
cat >nb123-clamp-float-trap.ache <<'EOF'
fn main() { print(str_float(clamp(1.0, 5.0, 2.0))) }
EOF
run_probe nb123-clamp-float-trap 1
cat >nb123-signum-nan.ache <<'EOF'
fn main() { print(signum(parse_float("nan"))) }
EOF
run_probe nb123-signum-nan 1
cat >nb123-pow-neg.ache <<'EOF'
fn main() { print(pow_int(2, -1)) }
EOF
run_probe nb123-pow-neg 1
cat >nb123-pow-overflow.ache <<'EOF'
fn main() { print(pow_int(2, 63)) }
EOF
run_probe nb123-pow-overflow 1
for src in 'fn main() { print(capitalize(1)) }' \
           'fn main() { print(clamp(1, 2)) }' \
           'fn main() { print(clamp(1, 2.0, 3)) }' \
           'fn main() { print(is_alnum("a")) }' \
           'fn main() { print(pow_int(2.0, 3)) }' \
           'fn main() { print(signum("x")) }' \
           'fn main() { let m = map_new() print(map_remove(m, "a")) }'; do
    printf '%s\n' "$src" >nb123-reject.ache
    seed_reject nb123-reject.ache
done
echo "PASS native last-six builtin probes"
# Float compound assignment promotes an int right side, as the
# checker rules it, on locals and struct fields alike.
cat >floatcompound.ache <<'EOF'
struct P { x: float }
fn main() {
    let mut f = 1.5
    f += 1
    print(str_float(f))
    f -= 2
    print(str_float(f))
    f *= 4
    print(str_float(f))
    f /= 2
    print(str_float(f))
    let mut p = P(0.5)
    p.x += 2
    print(str_float(p.x))
    p.x *= 3
    print(str_float(p.x))
}
EOF
run_probe floatcompound
echo "PASS native float compound assignment promotion"
# The same clean rejection for shapes the checker rejects outside
# maps: reserved names beyond the dispatched builtins, assignment
# through an immutable or non-identifier index base, a local
# shadowing the function it calls, and exit used as a value.
cat >rej-reserved-lower.ache <<'EOF'
fn lower(s: string) -> string {
    return "X"
}
fn main() {
    print(lower("a"))
}
EOF
cat >rej-reserved-local.ache <<'EOF'
fn main() {
    let parse_int = 5
    print(parse_int)
}
EOF
cat >rej-index-immutable.ache <<'EOF'
fn main() {
    let mut m = map_new()
    map_set(m, "a", 1)
    let ks = map_keys(m)
    ks[0] = "z"
    print(ks[0])
}
EOF
cat >rej-index-temp.ache <<'EOF'
fn main() {
    let mut m = map_new()
    map_set(m, "a", 1)
    map_keys(m)[0] = "z"
    print(1)
}
EOF
cat >rej-shadow-call.ache <<'EOF'
fn f() -> int {
    return 7
}
fn main() {
    let f = 5
    print(f())
}
EOF
cat >rej-shadow-main.ache <<'EOF'
fn main() {
    let main = 5
    print(main())
}
EOF
cat >rej-exit-value.ache <<'EOF'
fn main() {
    print(exit(3))
}
EOF
for name in rej-reserved-lower rej-reserved-local rej-index-immutable \
            rej-index-temp rej-shadow-call rej-shadow-main \
            rej-exit-value; do
    map_reject "$name"
done
echo "PASS native checker-shape rejections"
# Bool and void are their own kinds, not int: a bool is not a map
# value or an if condition's int, a void call is not a value, a
# valued function must return on every path, and main returns int
# or nothing. The positive shapes below must still compile and run.
cat >boolvoid.ache <<'EOF'
fn yes() -> bool {
    return true
}
fn greet() {
    return print(9)
}
fn main() {
    let mut m = map_new()
    map_set(m, "a", 1)
    if map_has(m, "a") && yes() {
        print(map_get(m, "a"))
    }
    print(yes() == true)
    print(!yes())
    greet()
}
EOF
timeout 30 env -i PATH=/none ./N3 build boolvoid.ache -o boolvoid.bin
timeout 30 env -i PATH=/none ./boolvoid.bin >"$tmp/actual.out"
printf '1\n1\n0\n9\n' | cmp - "$tmp/actual.out"
echo "PASS native bool and void shapes"
# A NUL byte in a file read at runtime traps instead of becoming
# a string that map keys would conflate with its prefix, and a
# NUL in source rejects at compile time, both exactly like the
# seed.
cat >nulkey.ache <<'EOF'
fn main() {
    let mut m = map_new()
    let k = read_file("nuldata.bin")
    map_set(m, k, 42)
    print(map_len(m))
}
EOF
printf 'a\0b' >nuldata.bin
run_probe nulkey 1
printf 'fn main() { print("a\0b") }\n' >nulsrc.ache
seed_reject nulsrc.ache
echo "PASS native NUL byte rejections"
# Float: literals, arithmetic, comparisons, parse/str/print and
# the math builtins match the C backend bit for bit, including
# NaN unordered comparisons, signed zero, subnormals and the
# int-to-float promotion precision of the C backend.
cat >float.ache <<'EOF'
fn area(r: float) -> float {
    return 3.141592653589793 * r * r
}
let mut g = 1.5
let h = parse_float("2.25")
fn main() -> int {
    print(1.5 * 4.0)
    print(area(2.0))
    print(0.1 + 0.2)
    print(str_float(0.1 + 0.2))
    print(parse_float("2.5e-324"))
    print(str_float(parse_float("5e-324")))
    print(str_float(parse_float("1.7976931348623157e308")))
    print(str_float(parse_float("2.2250738585072011e-308")))
    let x = parse_float("nan")
    print(x == x)
    print(x != x)
    print(x < 1.0)
    print(x <= x)
    print(x >= x)
    print(-0.0 == 0.0)
    print(str_float(-0.0))
    print(1.0 / 0.0)
    print(-1.0 / 0.0)
    print(0.0 / 0.0)
    print(-x)
    g += 0.5
    print(g)
    print(1 + 0.5)
    print(9007199254740993 > 9007199254740992.0)
    print(9007199254740993 < 9007199254740994.0)
    print(floor(-1.5))
    print(ceil(-1.5))
    print(floor(4503599627370496.0))
    print(sqrt(2.0))
    print(str_float(sqrt(2.0)))
    print(sqrt(-1.0))
    print(sqrt(parse_float("-inf")))
    print(abs(-x))
    print(0e999)
    print(str_float(-0e999))
    print(0.0e-999)
    print(is_nan(x))
    print(is_inf(1.0 / 0.0))
    print(is_finite(1.0))
    print(abs(-2.5))
    print(str_float(min(0.0, -0.0)))
    print(str_float(max(0.0, -0.0)))
    print(min(x, 1.0))
    print(h)
    print(abs(-5))
    print(min(3, 7))
    print(max(3, 7))
    let cases = ["0.1", "1e16", "1e15", "0.0001", "0.00001",
                 "123456789.123456789", "5e-324", "4.9e-324",
                 "2.4703282292062328e-324", "1.8e308", "-1.8e308",
                 "abc", "", "1.5.5", "0x1p4", " 2.5 ", ".5", "5.",
                 "1e", "infinity", "NaN", "-0", "0e999"]
    for c in cases {
        let v = parse_float(c)
        print(str_float(v))
        print(v)
    }
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build float.ache -o float.bin
timeout 30 env -i PATH=/none ./float.bin >"$tmp/actual.out"
"$tmp/seed" check float.ache >/dev/null
"$tmp/seed" emit-c float.ache >"$tmp/float.c"
cc -O1 "$tmp/float.c" -o "$tmp/float.ref"
"$tmp/float.ref" >"$tmp/reference.out"
cmp "$tmp/reference.out" "$tmp/actual.out"
echo "PASS native float differential"
# fib.ache prints a float product; it compiles and runs now.
timeout 30 env -i PATH=/none ./N3 build fib.ache -o fib.bin
timeout 30 env -i PATH=/none ./fib.bin >"$tmp/actual.out"
"$tmp/seed" emit-c fib.ache >"$tmp/fib.c"
cc -O1 "$tmp/fib.c" -o "$tmp/fib.ref"
"$tmp/fib.ref" >"$tmp/reference.out"
cmp "$tmp/reference.out" "$tmp/actual.out"
printf 'hello ache\n0\n1\n1\n2\n3\n5\n8\n13\n21\n34\n5050\n6.0\n1\n' \
    | cmp - "$tmp/actual.out"
echo "PASS native fib example"
# Float shapes the checker rejects reject here too, with the
# checker's own diagnostic: rc 1, no output, instead of
# reinterpreting bits.
while IFS='|' read -r name src; do
    printf '%s\n' "$src" >floatbad.ache
    seed_reject floatbad.ache
done <<'EOF'
operator % on float|fn main() -> int { print(1.5 % 1.0) return 0 }
operand types for ==|fn main() -> int { print(1.0 == 1) return 0 }
operand types for +|fn main() -> int { print(true + 1.5) return 0 }
array element type|fn main() -> int { let a = [1.5, 2.5] print(len(a)) return 0 }
assignment type|fn main() -> int { let mut x = 1.0 x = 2 print(x) return 0 }
assignment type|fn main() -> int { let mut x = 1 x = 2.0 print(x) return 0 }
return type|fn f() -> float { return 1 } fn main() -> int { print(f()) return 0 }
argument type f|fn f(x: float) -> float { return x } fn main() -> int { print(f(1)) return 0 }
str_float type|fn main() -> int { print(str_float(1)) return 0 }
parse_float type|fn main() -> int { print(parse_float(1.5)) return 0 }
abs type|fn main() -> int { print(abs(true)) return 0 }
float literal out of range 1e999|fn main() -> int { print(1e999) return 0 }
float literal out of range 1e-999|fn main() -> int { print(1e-999) return 0 }
if condition type|fn main() -> int { if 1.5 { print(1) } return 0 }
unary operand type|fn main() -> int { print(~1.5) return 0 }
main return type|fn main() -> float { return 1.5 }
EOF
echo "PASS native float rejections"
# A bare int literal past the signed 64-bit range rejects like
# the checker, decimal and hex alike; only a unary minus may
# carry the one-past magnitude, as the smallest int.
while IFS='|' read -r name src; do
    printf '%s\n' "$src" >intbad.ache
    seed_reject intbad.ache
done <<'EOF'
integer literal out of range 9223372036854775808|fn main() -> int { print(9223372036854775808) return 0 }
integer literal out of range 99999999999999999999999999|fn main() -> int { print(99999999999999999999999999) return 0 }
integer literal out of range 0x8000000000000000|fn main() -> int { print(0x8000000000000000) return 0 }
integer literal out of range 0xFFFF_FFFF_FFFF_FFFF|fn main() -> int { print(0xFFFF_FFFF_FFFF_FFFF) return 0 }
integer literal out of range 9223372036854775809|fn main() -> int { print(-9223372036854775809) return 0 }
integer literal out of range 92233720368547758080|fn main() -> int { print(-92233720368547758080) return 0 }
integer literal out of range 0x80000000000000000|fn main() -> int { print(-0x80000000000000000) return 0 }
integer literal out of range 92233720368547758080|fn main() -> int { print(match 0 { -92233720368547758080 => 1, _ => 2 }) return 0 }
integer literal out of range 92233720368547758081|fn main() -> int { print(-92233720368547758081) return 0 }
integer literal out of range 9223372036854775808_0|fn main() -> int { print(-9223372036854775808_0) return 0 }
integer literal out of range 0x80000000000000000|fn main() -> int { print(match 0 { -0x80000000000000000 => 1, _ => 2 }) return 0 }
EOF
cat >intmin.ache <<'EOF'
fn main() -> int {
    print(-9223372036854775808)
    print(-0x8000000000000000)
    print(9223372036854775807)
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build intmin.ache -o intmin.bin
chmod 700 intmin.bin
[[ $(./intmin.bin) == $'-9223372036854775808\n-9223372036854775808\n9223372036854775807' ]]
# A long run of leading zeros is still a small literal, and
# the chunked scan keeps it from costing quadratic time.
printf 'fn main() -> int { print(%s1) print(-%s9223372036854775808) return 0 }\n' \
    "$(printf '0%.0s' $(seq 20000))" "$(printf '0%.0s' $(seq 20000))" >intzeros.ache
timeout 30 env -i PATH=/none ./N3 build intzeros.ache -o intzeros.bin
chmod 700 intzeros.bin
[[ $(./intzeros.bin) == $'1\n-9223372036854775808' ]]
echo "PASS native int literal range"
# String match arms dedupe on decoded bytes through a map, and
# an empty-string arm is a real arm, not a sentinel: two of
# them reject as duplicates.
cat >strdup.ache <<'EOF'
fn main() -> int {
    print(match "" { "" => 1, "a" => 2, "" => 3, _ => 4 })
    return 0
}
EOF
seed_reject strdup.ache
cat >strempty.ache <<'EOF'
fn main() -> int {
    print(match "" { "" => 1, "a" => 2, _ => 3 })
    print(match "a" { "" => 1, "a" => 2, _ => 3 })
    return 0
}
EOF
timeout 30 env -i PATH=/none ./N3 build strempty.ache -o strempty.bin
chmod 700 strempty.bin
[[ $(./strempty.bin) == $'1\n2' ]]
echo "PASS native string match arm dedupe"
# The float runtime's own names are reserved here even though
# the seed checker does not reserve them: a user declaration
# with either runtime prefix rejects cleanly instead of
# colliding with the pre-registered runtime.
while IFS='|' read -r name src; do
    printf '%s\n' "$src" >floatbad.ache
    status=0
    timeout 30 env -i PATH=/none ./N3 build floatbad.ache -o floatbad.unsupported \
        </dev/null >"$tmp/out" 2>"$tmp/err" || status=$?
    [[ $status == 1 && ! -e floatbad.unsupported && ! -s "$tmp/out" ]]
    grep -Fxq "native subset: $name" "$tmp/err"
done <<'EOF'
reserved name ache_native_rt_foo|fn ache_native_rt_foo() -> int { return 1 } fn main() -> int { print(ache_native_rt_foo()) return 0 }
reserved name ache_native_rt_x|let ache_native_rt_x = 1 fn main() -> int { print(ache_native_rt_x) return 0 }
reserved name ache_native_cc_*|fn ache_native_cc_big_alloc() -> int { return 1 } fn main() -> int { print(ache_native_cc_big_alloc()) return 0 }
EOF
echo "PASS native float runtime name rejections"
# copy() duplicates arrays (int and string), maps and strings; a
# mutable binding may not alias an immutable array or map, and
# pushing to an immutable array rejects, matching the checker.
# The map copy is mutated and grown past two rehashes while the
# original keeps its length, value and keys, and a global copy
# initializer gets its own array.
cat >copy.ache <<'EOF'
let G = [10];
let mut H = copy(G);
fn main() -> int {
    push(H, 11);
    print(len(G));
    print(len(H));
    print(H[1]);
    let a = [1, 2];
    let mut b = copy(a);
    push(b, 3);
    b[0] = 9;
    print(len(a));
    print(a[0]);
    print(len(b));
    print(b[0]);
    let s = "hi";
    let mut t = copy(s);
    t += "!";
    print(s);
    print(t);
    let mut xs = ["x", "y"];
    let mut ys = copy(xs);
    push(ys, "z");
    print(len(xs));
    print(ys[2]);
    let mut m = map_new();
    map_set(m, "k", 1);
    let mut n = copy(m);
    map_set(n, "k", 7);
    map_set(n, "j", 8);
    let mut i = 0;
    while i < 40 {
        map_set(n, "k" + str(i), i);
        i += 1;
    }
    map_set(m, "k", 3);
    print(map_len(m));
    print(map_get(m, "k"));
    print(map_len(n));
    print(map_get(n, "k"));
    print(map_get(n, "k39"));
    if map_has(m, "j") { print(1); } else { print(0); }
    if map_has(m, "k39") { print(1); } else { print(0); }
    let mut e = map_new();
    let mut f = copy(e);
    map_set(f, "a", 1);
    print(map_len(e));
    print(map_get(f, "a"));
    return 0;
}
EOF
timeout 30 env -i PATH=/none ./N3 build copy.ache -o copy.bin
timeout 30 env -i PATH=/none ./copy.bin >"$tmp/actual.out"
"$tmp/seed" emit-c copy.ache >"$tmp/copy.c"
cc -O1 "$tmp/copy.c" -o "$tmp/copy.ref"
"$tmp/copy.ref" >"$tmp/reference.out"
cmp "$tmp/reference.out" "$tmp/actual.out"
while IFS='|' read -r name src; do
    printf '%s\n' "$src" >aliasbad.ache
    seed_reject aliasbad.ache
done <<'EOF'
cannot bind a mutable alias of an immutable value to 'b'|fn main() -> int { let a = [1] let mut b = a push(b, 2) return 0 }
cannot assign a mutable alias of an immutable value to 'b'|fn main() -> int { let a = [1] let mut b = [0] b = a push(b, 2) return 0 }
cannot assign a mutable alias of an immutable value to 'b'|fn main() -> int { let a = [1] let mut b = [0] let mut c = (b = a) push(c, 2) return 0 }
cannot bind a mutable alias of an immutable value to 'b'|fn main() -> int { let a = [1] let mut b = match 1 { 1 => a, _ => [9] } push(b, 2) return 0 }
cannot bind a mutable alias of an immutable value to 'n'|fn main() -> int { let m = map_new() let mut n = m map_set(n, "k", 1) return 0 }
cannot bind a mutable alias of an immutable value to 'H'|let G = [1] let mut H = G fn main() -> int { push(H, 2) return 0 }
push on immutable a|fn main() -> int { let a = [1] push(a, 2) return 0 }
assignment to immutable a|fn main() -> int { let a = [1] a = [2] return 0 }
assignment through immutable a|fn main() -> int { let a = [1] a[0] = 2 return 0 }
reserved name copy|fn main() -> int { let copy = [1] print(len(copy)) return 0 }
copy type|fn main() -> int { print(copy(1)) return 0 }
copy type|fn main() -> int { print(copy(1.5)) return 0 }
copy type|fn main() -> int { print(copy(true)) return 0 }
EOF
echo "PASS native copy and immutable alias rejections"
# check/emit used to reject on parse_float, the next
# unsupported builtin in both files. With float support they
# compile whole and agree with the seed: check accepts
# float.ache and emit produces byte-identical C for it.
timeout 30 env -i PATH=/none ./N3 build check.ache -o check.bin
timeout 30 env -i PATH=/none ./check.bin float.ache >"$tmp/actual.out"
printf 'ok\n' | cmp - "$tmp/actual.out"
timeout 30 env -i PATH=/none ./N3 build emit.ache -o emit.bin
timeout 30 env -i PATH=/none ./emit.bin float.ache >"$tmp/actual.out"
cmp "$tmp/float.c" "$tmp/actual.out"
echo "PASS native check/emit compile and match seed"
# The negative corpus: one program per "=== name" block. The
# natively compiled check.ache must agree with the seed as well.
mkdir reject
awk '/^=== /{close(f); f = $2; gsub("/", "-", f); f = "reject/" f ".ache"
              printf "" >f; next} {print >f}' "$root/tests/native-reject.cases"
cases=0
for f in reject/*.ache; do
    seed_reject "$f"
    status=0
    timeout 30 env -i PATH=/none ./check.bin "$f" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || status=$?
    [[ $status == 1 ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
    cases=$((cases + 1))
done
# A name collision after the split would silently drop a case.
[[ $cases == "$(grep -c '^=== ' "$root/tests/native-reject.cases")" ]]
echo "PASS native rejections match seed: $cases programs"
# Legal programs outside the lowered subset: the checker accepts
# them, so the lowerer must refuse by name instead of miscompiling.
while IFS='|' read -r want src; do
    printf '%s\n' "$src" >subset.ache
    "$tmp/seed" check subset.ache >/dev/null
    status=0
    timeout 30 env -i PATH=/none ./N3 build subset.ache -o subset.unsupported \
        >"$tmp/out" 2>"$tmp/err" || status=$?
    [[ $status == 1 && ! -e subset.unsupported && ! -s "$tmp/out" ]]
    printf 'native subset: %s\n' "$want" | cmp - "$tmp/err"
done <<'EOF'
more than six parameters|fn f(a: int, b: int, c: int, d: int, e: int, g: int, h: int) -> int { return a } fn main() { print(f(1, 2, 3, 4, 5, 6, 7)) }
function call in global initializer f|fn f() -> int { return 1 } let g = f() fn main() { print(g) }
EOF
echo "PASS native subset rejections"
# Shapes only the checker may judge: a function that cannot fall
# off its end because it loops or exits, an inner binding that
# shadows a local, a global or a function it never calls, and
# nesting as deep as the checker allows.
cat >legal.ache <<'EOF'
let g = 1
fn spin(n: int) -> int {
    let mut i = n
    while true {
        i += 1
        if i > 9 { return i }
    }
}
fn quit() -> int {
    exit(4)
}
fn unused() -> int { return 1 }
fn main() -> int {
    let x = 1
    if true {
        let x = "inner"
        let g = 2.5
        let unused = true
        print(x)
        print(g)
        print(unused)
    }
    print(x + g)
    print(spin(0))
    return quit()
}
EOF
run_probe legal 4
awk 'BEGIN {
    printf "fn main() {\n"
    for (i = 0; i < 250; i++) printf "if true {"
    printf "print(1"
    for (i = 0; i < 400; i++) printf " + 1"
    printf ")"
    for (i = 0; i < 250; i++) printf "}"
    printf "\n}\n"
}' >deep.ache
run_probe deep
echo "PASS native legal shapes the checker accepts"
# Runtime traps carry the C backend's text and exit status.
traps=0
while IFS='|' read -r want src; do
    printf '%s\n' "$src" >trap.ache
    rm -f trap.bin
    run_probe trap "$want"
    [[ -s "$tmp/actual.err" ]]
    traps=$((traps + 1))
done <<'EOF'
1|fn main() { let z = 0 print(1) print(1 / z) }
1|fn main() { let z = 0 print(1 % z) }
1|fn main() { let m = -9223372036854775807 - 1 let d = -1 print(m / d) }
1|fn main() { let n = 64 print(1 << n) }
1|fn main() { let n = -1 print(1 >> n) }
1|fn main() { print(byte_at("abc", 3)) }
1|fn main() { print(byte_at("abc", -1)) }
1|fn main() { print(slice("abc", 2, 1)) }
1|fn main() { print(slice("abc", 0, 4)) }
1|fn main() { print(chr(0)) }
1|fn main() { print(chr(256)) }
1|fn main() { let a = [1, 2] print(a[2]) }
1|fn main() { let a = ["x"] print(a[-9223372036854775807 - 1]) }
1|fn main() { let mut a = [1, 2] a[5] = 1 }
1|fn main() { let mut a = [1, 2] a[5] += 1 }
1|fn main() { print(abs(-9223372036854775807 - 1)) }
1|fn main() { print(arg(1)) }
1|fn main() { print(write_bytes("trap.out", [1, 256])) }
2|fn main() { print(read_file("no-such-file")) }
2|fn main() { print(read_file(".")) }
1|fn f(n: int) -> int { let s = str(f(n + 1)) return len(s) } fn main() { print(f(0)) }
EOF
[[ ! -e trap.out && $traps == 21 ]]
# A trap naming a path or key escapes control bytes, as in the
# C backend, instead of handing raw ESC/BEL/DEL to the terminal.
printf 'fn main() { let m = map_new() print(map_get(m, "A\033]52;c;aGVsbG8=\007B\177C")) }\n' >ctrlkey.ache
run_probe ctrlkey 1
printf 'fn main() { print(read_file("no\033[31msuch")) }\n' >ctrlpath.ache
run_probe ctrlpath 2
# Address space is capped so that the doubling fails early.
cat >oom.ache <<'EOF'
fn main() {
    let mut s = "0123456789abcdef"
    while true { s += s }
}
EOF
(ulimit -v 200000; run_probe oom 1; [[ -s "$tmp/actual.err" ]])
# A source the CLI cannot use is named too, with its exit code.
status=0
timeout 30 env -i PATH=/none ./N3 build no-such.ache -o none.bin 2>"$tmp/err" || status=$?
[[ $status == 2 && ! -e none.bin ]]
printf 'ache: cannot read no-such.ache\n' | cmp - "$tmp/err"
head -c 2097153 /dev/zero | tr '\0' ' ' >big.ache
status=0
timeout 30 env -i PATH=/none ./N3 build big.ache -o big.bin 2>"$tmp/err" || status=$?
[[ $status == 2 && ! -e big.bin ]]
printf 'ache: cannot read big.ache\n' | cmp - "$tmp/err"
echo "PASS native runtime traps match C reference"
# join sizes its result once: a prefix copied per part would need
# gigabytes here. The strings also outnumber the slots of the
# length cache, so a stale entry would show.
cat >joinlen.ache <<'EOF'
fn main() {
    let mut parts = split("", ",")
    print(len(join(parts, "")))
    let mut unit = ""
    for i in 0..20000 {
        if i % 97 == 0 { unit = "" }
        unit += chr(97 + i % 26)
        push(parts, unit)
    }
    let all = join(parts, "")
    print(len(all))
    let mut sum = 0
    for p in parts { sum += len(p) + byte_at(p, len(p) - 1) }
    for p in parts { sum += len(p) * 3 }
    print(sum)
    print(slice(all, 0, 200))
    print(slice(all, len(all) - 200, len(all)))
}
EOF
(ulimit -v 2000000; run_probe joinlen)
echo "PASS native join and length cache"
# Quadratic regressions. A wall-clock timeout alone cannot lock
# these out: on a loaded machine wall time inflates roughly tenfold
# while the indexed compile needs well under a second of CPU, so a
# timeout generous enough for loaded CI would also let a quadratic
# compile through on a quiet machine. Budget total CPU (user+sys,
# immune to scheduling load) instead, with a generous wall timeout
# as a backstop. The sizes below put the old quadratic paths at
# tens of seconds of CPU and the indexed paths under a second, so
# the 3s budget separates them with several-fold margin.
export LC_ALL=C
compile_budget() {
    # $1 source, $2 output, $3 total-CPU budget in seconds.
    local status=0 cpu
    TIMEFORMAT='%U %S'
    { time timeout 120 env -i PATH=/none ./N3 build "$1" -o "$2" \
        >"$tmp/cpu.out" 2>"$tmp/cpu.err"; } \
        2>"$tmp/cpu.time" || status=$?
    cpu=$(awk 'NF == 2 && $1 ~ /^[0-9]+\.[0-9]+$/ && $2 ~ /^[0-9]+\.[0-9]+$/ \
               { print $1 + $2 }' "$tmp/cpu.time")
    if [[ $status != 0 || -z $cpu ]]; then
        echo "FAIL native quadratic regression: $1 compile status $status (CPU '${cpu:-unparsed}')"
        cat "$tmp/cpu.err"
        exit 1
    fi
    if ! awk -v cpu="$cpu" -v budget="$3" \
            'BEGIN { exit !(cpu < budget) }'; then
        echo "FAIL native quadratic regression: $1 took ${cpu}s CPU, budget $3s"
        exit 1
    fi
    echo "native quadratic regression: $1 compiled in ${cpu}s CPU (budget $3s)"
}
# Many symbols: 8000 functions, 32000 globals and 8000 locals, then
# 100000 lookups of the earliest local and 100000 calls of the last
# function, the worst case for a linear scan of either table or of
# the top-level declarations while collecting them. The product
# prints v0 + v7999 + f0() + f7999().
awk 'BEGIN {
    fns = 8000; globals = 32000; locals = 8000; refs = 100000; calls = 100000
    for (i = 0; i < fns; i++) printf "fn f%d()->int{return %d}\n", i, i
    for (i = 0; i < globals; i++) printf "let g%d=%d\n", i, i
    print "fn main()->int{"
    for (i = 0; i < locals; i++) printf "let v%d=%d\n", i, i
    for (i = 0; i < refs; i++) print "v0"
    for (i = 0; i < calls; i++) printf "f%d()\n", fns - 1
    printf "print(v0+v%d+f0()+f%d())\nreturn 0}\n", locals - 1, fns - 1
}' >manysym.ache
compile_budget manysym.ache manysym.bin 3
timeout 30 env -i PATH=/none ./manysym.bin >"$tmp/actual.out"
printf '15998\n' | cmp - "$tmp/actual.out"
echo "PASS native many-symbols compile is not quadratic"
# One long string literal: 4096 repeats of a 32-byte unit (with
# \n and \t escapes at every unit boundary, so a chunked decode
# cannot drop or mangle them) is a 131072-byte literal. Building
# or emitting it byte by byte with a fresh length scan or copy of
# the prefix per byte is quadratic in its length. The product
# prints the length and the literal itself, compared byte for
# byte against the generated expectation.
awk -v src=longlit.ache -v expected="$tmp/longlit.expected" 'BEGIN {
    unit_src = "abcdefghijklmnopqrstuvwxyz0123\\n\\t"
    unit_out = "abcdefghijklmnopqrstuvwxyz0123\n\t"
    reps = 4096
    printf "fn main() -> int {\n    let s = \"" >src
    for (i = 0; i < reps; i++) printf "%s", unit_src >src
    printf "\"\n    print(len(s))\n    print(s)\n    return 0\n}\n" >src
    printf "%d\n", reps * length(unit_out) >expected
    for (i = 0; i < reps; i++) printf "%s", unit_out >expected
    printf "\n" >expected
}'
compile_budget longlit.ache longlit.bin 3
timeout 30 env -i PATH=/none ./longlit.bin >"$tmp/actual.out"
cmp "$tmp/longlit.expected" "$tmp/actual.out"
echo "PASS native long-literal compile is not quadratic"
# The checker reads number literals bytewise: 200000 digits each.
awk 'BEGIN {
    for (i = 0; i < 200000; i++) z = z "0"
    printf "fn main() {\n    print(%s7)\n    print(0x%s7)\n    print(1.%s5)\n}\n", z, z, z
}' >longnum.ache
compile_budget longnum.ache longnum.bin 3
timeout 30 env -i PATH=/none ./longnum.bin >"$tmp/actual.out"
printf '7\n7\n1.0\n' | cmp - "$tmp/actual.out"
echo "PASS native long-number compile is not quadratic"
# read_file matches the C backend at any size and on failure:
# a 3 MiB file (past the old 2 MiB native cap) reads whole,
# a missing path and /dev/stdout are "cannot open <path>"
# exit 2, a directory is "cannot read <path>" exit 2, a NUL
# byte is "error: NUL byte in <path>" exit 1, and /dev/stdin
# reads stdin. Each probe is compared against the C
# reference on stdout, stderr and exit status.
awk 'BEGIN { for (i = 0; i < 3000000; i++) printf "x" }' >big.txt
cat >readbig.ache <<'EOF'
fn main() -> int {
    let s = read_file("big.txt")
    print(len(s))
    print(byte_at(s, 2999999))
    let t = read_file("big.txt")
    print(len(t))
    print(len(s))
    return 0
}
EOF
run_probe readbig 0
cat >readmissing.ache <<'EOF'
fn main() -> int { print(read_file("missing.txt")) return 0 }
EOF
run_probe readmissing 2
cat >readdir.ache <<'EOF'
fn main() -> int { print(read_file(".")) return 0 }
EOF
run_probe readdir 2
cat >readdevstdout.ache <<'EOF'
fn main() -> int { print(len(read_file("/dev/stdout"))) return 0 }
EOF
run_probe readdevstdout 2
printf 'a\0b' >nul.txt
cat >readnul.ache <<'EOF'
fn main() -> int { print(len(read_file("nul.txt"))) return 0 }
EOF
run_probe readnul 1
cat >readstdin.ache <<'EOF'
fn main() -> int { print(len(read_file("/dev/stdin"))) return 0 }
EOF
timeout 30 env -i PATH=/none ./N3 build readstdin.ache -o readstdin.bin
"$tmp/seed" emit-c readstdin.ache >readstdin.c
cc -O1 readstdin.c -o readstdin.ref
printf 'hello stdin' | timeout 30 env -i PATH=/none ./readstdin.bin \
    >"$tmp/actual.out" 2>"$tmp/actual.err"
printf 'hello stdin' | timeout 30 env -i PATH=/none ./readstdin.ref \
    >"$tmp/reference.out" 2>"$tmp/reference.err"
cmp "$tmp/reference.out" "$tmp/actual.out"
cmp "$tmp/reference.err" "$tmp/actual.err"
printf '11\n' | cmp - "$tmp/actual.out"
echo "PASS native read_file matches C reference"
cat >slicearray.ache <<'EOF'
fn main() -> int {
    let xs = [10, 20, 30, 40]
    let mid = slice(xs, 1, 3)
    print(len(mid)) print(mid[0]) print(mid[1])
    print(len(slice(xs, 4, 4)))
    let words = ["ache", "blood", "ache"]
    print(slice(words, 1, 3)[0])
    return 0
}
EOF
run_probe slicearray 0
cat >slicebad.ache <<'EOF'
fn main() -> int { print(len(slice([1, 2], 0, 5))) return 0 }
EOF
run_probe slicebad 1
echo "PASS native array slice"
cat >splitjoin.ache <<'EOF'
fn main() -> int {
    print(len(split("", ",")))
    print(len(split("abc", "")))
    print(split("a,,b", ",")[1] == "")
    print(len(split("aaaa", "aa")))
    print(len(split("aaa", "aa")))
    print(split("a--b--c", "--")[2])
    print(join(["a", "b"], "-"))
    print(join(split("x,y,z", ","), "+"))
    print(join(split("", ","), "-") == "")
    return 0
}
EOF
run_probe splitjoin 0
echo "PASS native general split and join"
cat >envproc.ache <<'EOF'
fn main() -> int {
    print(env_get("ACHE_TEST_NEW"))
    print(env_set("ACHE_TEST_NEW", "one"))
    let before = env_get("ACHE_TEST_NEW")
    print(env_set("ACHE_TEST_NEW", "second"))
    print(before)
    print(env_get("ACHE_TEST_NEW"))
    print(env_set("", "x"))
    print(env_set("A=B", "x"))
    print(env_unset("ACHE_TEST_NEW"))
    print(env_has("ACHE_TEST_NEW"))
    print(env_unset("ACHE_TEST_NEW"))
    print(pid() > 0)
    print(pid() == pid())
    print(len(cwd()) > 0)
    print(chdir("/"))
    print(cwd())
    print(chdir("/no-such-dir-xyz"))
    print(cwd())
    return 0
}
EOF
run_probe envproc 0
echo "PASS native env_set/env_unset/cwd/chdir/pid"
# Full compiler sources: each standalone tool builds natively
# and matches the C seed on stdout, stderr and exit status.
# lower.ache and cli.ache are not complete programs; they are
# compiled as part of native.ache, which the fixed point covers.
for tool in lex parse check emit elf; do
    timeout 30 env -i PATH=/none ./N3 build "$tool.ache" -o "$tool.native.bin"
    "$tmp/seed" emit-c "$tool.ache" >"$tool.seed.c"
    cc -O1 "$tool.seed.c" -o "$tool.seed.bin"
done
for src in lex.ache parse.ache check.ache emit.ache elf.ache native.ache \
           hello.ache; do
    for tool in lex parse check; do
        nrc=0; rrc=0
        timeout 30 env -i PATH=/none "./$tool.native.bin" "$src" \
            >"$tmp/actual.out" 2>"$tmp/actual.err" || nrc=$?
        timeout 30 env -i PATH=/none "./$tool.seed.bin" "$src" \
            >"$tmp/reference.out" 2>"$tmp/reference.err" || rrc=$?
        [[ $nrc == "$rrc" ]]
        cmp "$tmp/reference.out" "$tmp/actual.out"
        cmp "$tmp/reference.err" "$tmp/actual.err"
    done
    nrc=0; rrc=0
    timeout 30 env -i PATH=/none ./emit.native.bin "$src" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || nrc=$?
    timeout 30 env -i PATH=/none ./emit.seed.bin "$src" \
        >"$tmp/reference.out" 2>"$tmp/reference.err" || rrc=$?
    [[ $nrc == "$rrc" ]]
    cmp "$tmp/reference.out" "$tmp/actual.out"
    cmp "$tmp/reference.err" "$tmp/actual.err"
done
timeout 30 env -i PATH=/none ./elf.native.bin elf-native.demo
timeout 30 env -i PATH=/none ./elf.seed.bin elf-seed.demo
cmp elf-native.demo elf-seed.demo
# Incomplete compiler fragments stay rejected: rc 1, empty
# stdout, no output file.
for frag in lower.ache cli.ache; do
    status=0
    timeout 30 env -i PATH=/none ./N3 build "$frag" -o "$frag.bin" \
        >"$tmp/actual.out" 2>"$tmp/actual.err" || status=$?
    [[ $status == 1 && ! -s "$tmp/actual.out" && ! -e "$frag.bin" ]]
done
echo "PASS native compiler sources match seed"
echo "ALL NATIVE TESTS PASS"
