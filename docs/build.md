# Building with `ache build --target`

One binary builds for every native target:

```
ache build --target <target> <input.ache> -o <output>
```

`--target=<target>`, `--output <output>`, and
`--output=<output>` are accepted spellings; `-f` /
`--force` replaces an existing output; `--` ends flag
parsing. The target is always named explicitly: there
is no default target and no plain two-positional form,
so a build never silently produces a binary for the
wrong machine.

## Targets

| Target | Output | Subset |
| --- | --- | --- |
| `linux-x86_64` | ELF64 executable | full native subset |
| `windows-x86_64` | PE32+ executable | int/float/string/array/map/struct/enum/match/proc_run/arg/arg_count/env/file builtins |
| `macos-arm64` | Mach-O executable, ad-hoc signed | int/float/string/array/map/struct/enum/match/proc_run/host builtins (arg, env_get, file probes) |
| `linux-arm64` | ELF64 executable | int/string/array/map/proc_run/host builtins (arg, env_get/env_has, file probes) |
| `wasm32-wasi` | WebAssembly module (WASI preview1) | int/string/array/map |
| `linux-riscv64` | ELF64 executable | int/string/array/map |
| `freebsd-x86_64` | ELF64 executable | int/string/array/map |
| `android-arm64` | ELF64 PIE for the Android linker | int/string/array/map/proc_run |

A program outside a target's subset is rejected
cleanly (a `<driver> subset: ...` diagnostic, exit 1)
before any output is written. See each driver header
under `compiler/native/` for the exact subset.

## Output rules

Arguments are fully validated before any file is
touched. An existing output is refused without
`--force`; output equal to the input, a directory, or
a non-regular file is refused always. Bytes are
compiled fully in memory, written to
`<output>.ache-tmp`, and renamed over the output, so a
failed compile never truncates an existing file.
Executable outputs get their execute bit set; PE and
wasm outputs do not.

Exit codes follow the seed convention: 0 success
(silent) and help/version, 1 source errors, 2 usage
and IO errors. Diagnostics go to stderr; help and
version go to stdout.

## How the unified binary is assembled

Each target driver is a standalone Ache program
(parser + format writer + driver, marker-sliced as in
`tests/run.sh`). `tools/assemble-build.ache` (built with the
stage0 compiler) concatenates
all eight drivers with per-target prefixed top-level
names behind the dispatcher in
`compiler/native/build.ache`, producing one Ache
program; compile it with the stage0 compiler (`ache build`)
like any driver. The unified binary's output
for a target is byte-identical to that target's
standalone driver output, which `tests/run.sh` pins.
The `linux-x86_64` chunk also carries the checker
(the slice of `compiler/check.ache` after its checker
marker), so that target runs the full checker before
lowering, exactly like the native bootstrap CLI in
`compiler/native/cli.ache` (`ache build <file.ache>
[-o <output>]`, Linux x86-64 only, no `--target`).
The other drivers validate their own subset and
reject anything outside it, including every reserved
builtin name they do not dispatch.

## Verification status

Emitting a binary for a target is not the same as
that binary being proven to run. In the test suite,
`linux-x86_64` output is executed on the host.
`linux-arm64` and `linux-riscv64` output is executed
under qemu user-mode emulation when qemu is
installed (for `linux-arm64` that includes the host
builtins -- `arg`/`arg_count`, `env_get`/`env_has`,
`read_file`/`write_file`, `is_file`/`file_size` --
and the `tests/platform-real.ache` runner's
linux-arm64 leg, whose probe builds there used a
host-architecture unified compiler binary; qemu
user mode is not real arm64 hardware, and no real
Linux arm64 machine has run these binaries yet),
and `wasm32-wasi` output under Node's
WASI preview1 host when Node is installed; when
those tools are absent the execution checks are
skipped, not faked -- check the `PASS`/`SKIP ...
execution` lines in the test log. `freebsd-x86_64`
output is executed only when the test host is
FreeBSD amd64. `android-arm64` output is validated
structurally only (format parsing, disassembly
spot-checks, determinism, subset rejection, and the
entry stub's `rt_sigaction` sequence ignoring SIGPIPE
and SIGXFSZ): no Android device/emulator has run these
binaries yet, and loader acceptance is unproven.
`windows-x86_64` output gets the same structural
validation in the test suite (including the `.pdata`
unwind tables and page probing of large stack frames),
and the platform-real `windows-x86_64` probe
set -- recursion, arrays, maps, stderr, non-ASCII
output, deep recursion, a trap, a closed pipe (producer
exits 2 with the write-failure message), struct, enum
with float payload, match, float printing, join, a
six-argument call, a large stack frame, and `proc_run`
(PATH search, exit codes, environment, redirection,
timeout) -- passed on
real Windows x86_64 hardware (Windows 11, build
26100, MSYS2/Git Bash host, 2027-01-02), proving loader
acceptance for those probe binaries. The
`arg`/`arg_count` probes added later -- a `proc_run`
round trip whose child reads back a spaced, empty,
quoted, backslashed and tabbed argv byte-identically,
plus the past-the-end trap -- were likewise executed
on that machine (2027-01-02). That run does not
prove distribution readiness: the PE is unsigned (no
Authenticode signature or publisher identity), and
SmartScreen behaviour for a downloaded copy, installer
packaging, and antivirus acceptance are untested. `macos-arm64` output gets the
same structural validation in the test suite (including
signature-hash recomputation), and the
platform-real `macos-arm64` probe set --
recursion, arrays, maps, stderr, non-ASCII output,
deep recursion, a trap, a closed pipe, struct, enum,
match, float, a six-argument call, a large stack
frame, proc_run, and ad-hoc signature verification --
passed
on real Apple Silicon hardware (macOS 26.6.2,
Darwin arm64, 2027-01-02), proving kernel/dyld
acceptance for those probe binaries. That run does
not prove distribution readiness: the binary is
ad-hoc signed by the compiler itself, not Developer
ID-signed, notarized, or packaged for distribution,
and Gatekeeper acceptance of a downloaded,
quarantined copy is untested (the test machine had
SIP and Gatekeeper assessments disabled). The Android
binary is a standalone PIE for shell-style contexts
(adb shell, Termux), not an
app-embeddable artifact.

`tests/platform-real.ache` is the real-hardware
harness for `macos-arm64` and `windows-x86_64`; there
is no shell launcher. On a machine that actually is
the target, build it for that target with a unified
compiler for the host (`$ACHE_BUILD_BIN`; the pinned
stage0 is a Linux x86-64 binary, so build the
compiler elsewhere and copy it over) and run it
naming the target explicitly:

```
# macOS arm64
"$ACHE_BUILD_BIN" build --target macos-arm64 \
    tests/platform-real.ache \
    -o /tmp/platform-real-runner --force
/tmp/platform-real-runner "$ACHE_BUILD_BIN" "" macos-arm64

# Windows x86_64, from MSYS2/Git Bash, POSIX paths
"$ACHE_BUILD_BIN" build --target windows-x86_64 \
    tests/platform-real.ache \
    -o /tmp/platform-real-runner.exe --force
/tmp/platform-real-runner.exe "$ACHE_BUILD_BIN" "" \
    windows-x86_64
```

The empty scratch argument selects the default
scratch directory under `$TMPDIR`, `$TEMP`, or
`/tmp`. The suite builds probe programs (recursion,
arrays, maps, stderr, non-ASCII output, deep
recursion, closed pipe, plus struct/enum/match/float
and a large-stack-frame probe on Windows and macOS,
a six-argument call, the `proc_run` corpora, the
Windows arg round trip, and ad-hoc signature
verification on macOS), runs them, and checks stdout,
stderr, and exit codes exactly; success is exit 0
with the execution `PASS` lines. Targets that do not
match the host are reported as `SKIP`, never as an
execution `PASS`; naming a target explicitly makes a
host mismatch a failure, so a real-machine CI leg
cannot silently skip. On a Linux x86_64 host
`tests/run.sh` builds and runs the suite the same
way and execution reports `SKIP` while the probe
cross-builds pass. On a Linux arm64 host the suite
cannot build for `linux-arm64` yet (below): that
build fails loudly with the subset diagnostic, and
the suite itself fails on such a host rather than
skipping, so real arm64 execution is uncovered
rather than skipped.

Every target except `linux-x86_64` compiles a subset
of the language (see each driver header under
`compiler/native/`): at most six parameters, a fixed
16 MiB allocation arena that is never freed, and
only the builtins its driver dispatches. Programs
outside a target's subset are rejected before any
output is written.

## Test suites: shell originals and Ache shadows

Two shell suites remain: `tests/run.sh` and
`tests/native.sh`. Each also builds and runs an Ache
shadow of part of itself. The platform-real suite
has no shell form left: `tests/platform-real.ache`
is authoritative and is built and run directly.
(The
bootstrap suite is the exception: it is already
`tests/bootstrap.ache` only, with no shell version.
See the bootstrap contract below.)

- `tests/run.ache` shadows `tests/run.sh`. It covers
  the pure file-reading checks (builtin-name,
  reserved-word, reserved-type-name, and
  `init_depth` sync guards; every builtin documented
  in `docs/language.md`; the VS Code extension files;
  no C sources in the tree) plus a child-process
  corpus: examples build and run against their
  goldens, lex/parse fixtures, the pack/dump round
  trip, the full 375-case reject corpus (with
  `check_diff` parity where the shell does it), the
  accept and CLI-contract corpora, and `check_diff`
  differential slices (examples/compiler, type-name,
  position, diverging-body and tail corpora). The
  bulk of `run.sh` is still shell only,
  including the per-target driver checks and
  structural validation described above.
- `tests/native.ache` is authoritative for the
  `tests/native.sh` groups whose shell originals were
  deleted: seed native backend, seed output
  tmp-symlink contract, size and cold self-compile,
  the CLI contract, `check` against the seed, plain
  builds, default output naming, the CLI output
  contract (unreadable input, bad source keeping an
  existing output, refusing output onto the input,
  broken-symlink temp with unreadable input and long
  name, rebuild and unwritable output), the output
  path guard, the selective-runtime ELF format
  and runtime closure probes, and the no-toolchain
  cc-shim/strace group (the shim is an Ache program
  alone on `PATH`; strace runs through `proc_run`).
  It also re-proves the assembly markers, stage0
  manifest hash and three-generation fixed point,
  whose shell forms stay as scaffolding; the umask
  variants and the trap-only runtime paths stay
  shell-only. The builtin-by-builtin native corpus
  is still shell only.
- `tests/platform-real.ache` is authoritative for
  the platform-real suite: host detection (including
  the Rosetta check), target selection, compiler
  validation, probe generation, and probe execution
  all live there; it is built for the host target
  with the unified compiler and run directly, as
  shown above.
  Non-matching hosts report `SKIP`, naming a target
  explicitly makes a host mismatch fail, and every
  probe cross-builds for its target on any host with
  a unified compiler: the generic probes
  (recursion/arrays/maps, stderr with non-ASCII
  output, deep recursion, trap, closed pipe) for
  `macos-arm64`, `windows-x86_64`, and `linux-arm64`,
  and the per-target probes for their targets (macOS
  aggregate, arena exhaustion, large stack frame,
  `proc_run` corpus and codesign; Windows aggregate,
  large stack frame, deep recursion, arg trap,
  `proc_run` corpus and arg round trip). On a host
  matching a requested target it also executes those
  probes through `proc_run`, checking stdout, stderr,
  and the exit code exactly; that path is live on
  macOS arm64, where the driver dispatches everything
  the suite uses. The suite also builds for
  `linux-arm64` and its linux-arm64 leg passes under
  qemu-aarch64 user mode; execution on a real Linux
  arm64 host is the one residual, because no unified
  compiler binary exists for that host yet.

- `tests/lspdriver.ache` and `tests/pkgdriver.ache`
  are authoritative for the LSP and package-manager
  groups in `tests/run.sh`: the first frames a whole
  editor conversation with `Content-Length` headers
  and checks every reply frame field by field, the
  second builds the path/git fixtures under scratch
  and runs each child with an emptied environment.
  The programs they drive, `tools/ache-lsp` and
  `tools/ache-pkg`, are still Python, as are the MCP
  server and its converters under `tools/ache-mcp/`
  (including the `.py` sample libraries, which are
  conversion inputs, not drivers). One Python test
  driver remains in this area: `tools/ache-mcp/
  test_mcp.py`, a large conversion corpus whose cases
  are embedded source programs in five languages with
  per-section assertions. The VS Code grammar checker
  is `tests/grammarcheck.ache`, built by concatenation
  over `std/json.ache` (whose `json_parse_strict`
  rejects duplicate keys in the manifests) and
  `std/regex.ache`, with an explicit scanner around
  the regex engine for the grammar's lookahead and
  lookbehind patterns (`(?=...)`, `(?<!...)`), which
  `std/regex.ache` deliberately rejects.

The shadows drive child processes through the
`proc_run` builtin, dispatched on five targets:

| Target | `proc_run` |
| --- | --- |
| `linux-x86_64`, `windows-x86_64`, `macos-arm64`, `linux-arm64`, `android-arm64` | dispatched (native runtime) |
| `wasm32-wasi`, `linux-riscv64`, `freebsd-x86_64` | reserved name, not dispatched: rejected as outside the subset |

The remaining subset drivers keep `proc_run` in
their reserved name list, so a program calling it
is rejected cleanly with that driver's subset
diagnostic rather than miscompiled. The same holds
for `rlimit_get`/`rlimit_set`, which only the
`linux-x86_64` driver dispatches: every other target
keeps both names reserved and rejects them cleanly.
They also postdate the stage0 seed, so compiler
sources must not call them. `env_get`,
`arg`/`arg_count`, and the other host builtins the
shadows use (`pid`, `clear`, `read_file`/`write_file`,
`is_file`/`file_size`, `mkdir_all`, array parameters)
are dispatched on `macos-arm64`, so
`platform-real.ache` builds and runs on a real Mac.
On `windows-x86_64`, `env_get`, `arg`/`arg_count`,
`read_file`/`write_file`, and `is_file`/`file_size`
are dispatched but `pid`, `mkdir_all`, `clear`, and
array parameters are not; the suite avoids those
four, so it cross-builds for Windows too, though
running the Ache suite itself on real Windows
hardware is still unproven (the probe set it carries
passed there in its shell form, above). On
`linux-arm64`, `arg`/`arg_count`, `env_get`/`env_has`,
`read_file`/`write_file`, and `is_file`/`file_size`
are dispatched but `pid`, `mkdir_all`, `clear`, and
array parameters are not; the suite avoids those
four, so it builds for that host too, though running
it on real Linux arm64 hardware still needs a
unified compiler binary for the host.
`proc_run` also postdates the stage0 seed, so the
shadows are built with a current compiler --
`run.ache` and `platform-real.ache` with the unified
binary, `native.ache` with the just-proven N3
generation -- never with the seed directly.

## Bootstrap contract

The compiler must stay rebuildable from a fixed,
historical starting point, not only from itself. Three
identical self-built generations prove a fixed point;
they do not prove the compiler is faithful to its
sources, and they say nothing about whether an older
compiler can still build the current sources. That
second property is the one that silently breaks when
the compiler sources start using a language feature
the previous compiler does not know yet, so it is
pinned explicitly.

`bootstrap/manifest.toml` is the contract. It names:

- a **frozen seed**: a historical revision whose
  `seed/native_build.c` (the native compiler emitted
  as C) is compiled on its own, with no hand-written
  C compiler involved, as stage 0. The frozen seed is
  never regenerated; moving it would move the trust
  root.
- **bridges**: historical revisions built in order,
  each by the previous stage, ending with a compiler
  that builds the current sources directly.
- **`minimum_direct_rev`**: the oldest compiler
  revision known to build the current compiler
  sources in one step.

`tests/bootstrap.ache` enforces it: frozen seed, then
each bridge, then the current sources iterated to a
fixed point, and the result must be byte-identical
to the daily build path (the pinned stage0 compiler
building the current sources). It needs the pinned
revisions in the local git history, so it runs in CI
on a full checkout; a missing revision is a failure,
not a skip. `tests/native.sh` remains the
current-version fixed-point and drift check.

### The Bootstrap Subset

Compiler sources (`compiler/check.ache`,
`compiler/elf.ache`, `compiler/native/lower.ache`,
`compiler/module.ache`, `compiler/driver.ache`, as
assembled by the marker recipe in `tests/native.sh`)
may only use
language features the `minimum_direct_rev` compiler
accepts. Today that subset is small, because the
compiler is written with parallel arrays and maps
rather than the richer types it implements: `int`,
`bool`, and `string` values, with `float` only as an
inferred local; `[int]` and `[string]` arrays,
including one array-typed parameter; string-to-int
maps through the map builtins; `let` annotations
only to type empty array literals; functions of at
most six parameters, with forward references and
recursion; `if`/`while`/`for`-in over string arrays;
and compound assignment (`+=`, `-=`, `*=`). The
assembled compiler uses no structs, enums, `match`,
lambdas, generics, or imports, and calls only about
forty of the builtins. Growing any of that is a
subset change and follows the two-stage rule below.
The operational definition is the pinned compiler
itself: if it rejects the assembled compiler
sources, the subset was exceeded, whatever this list
says.

### Two-stage rule for new features

A new language feature lands in the compiler first,
in a change whose compiler sources do not use it.
Only a later change may use it in the compiler
sources, and that change must first move
`minimum_direct_rev` (adding a bridge if the chain
needs one) and keep the bootstrap suite green.
Using a feature in the compiler sources in the same
change that introduces it breaks every older
compiler's ability to build the tree, and the break
is usually discovered years later, when the
intermediate revisions needed to repair it may no
longer build.

### What is trusted

A user with only Ache sources cannot start; the
trust root can be shrunk and published, not removed.
The daily path trusts the pinned stage0 compiler
binary. The audit path trusts the frozen historical
seed, the bridge sources, and the host C toolchain
for stage 0 only; every later stage runs with no C
toolchain on `PATH`. Byte-identity between the two
paths is evidence the chain is intact, not proof
against a self-propagating malicious compiler (the
trusting-trust problem); that would need an
independent implementation and diverse
double-compiling, which this contract does not claim.
