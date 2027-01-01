# Contributing to Ache

Thanks for helping. Ache is pre-1.0 and moves in small, verified
steps; the rules below are how the repository actually works.

## Building the seed compiler

From the repository root:

```sh
cc -O2 -Wall -Wextra -Werror -o seed/ache seed/ache.c seed/native_build.c
```

That is the exact command the test suite uses, except the suite
builds into its own per-run scratch directory so parallel runs
never collide. You rarely need to run it by hand.

`seed/native_build.c` is the native compiler (`ache build`)
emitted as C. After changing the native sources, rebuild it
from a working seed: assemble the same `native.ache` that
`tests/native.sh` writes, `emit-c` it, and rename the C
`main` to `ache_native_main`. The native suite fails if the
file drifts.

## Running the tests

From the repository root:

```sh
./tests/run.sh
```

A green run ends with `ALL TESTS PASS`. Run it before every commit
and before opening a pull request; a commit with red tests does
not land.

Both suites build into a per-run scratch directory under `TMPDIR`
(or `/tmp` when it is unset) and run the binaries they build there,
so `TMPDIR` must be on an exec-capable filesystem with room to
spare. If it points at a `noexec` mount (or a nearly full one),
the suites fail for environmental reasons; point `TMPDIR` at an
exec-capable directory and rerun.

### Native tests (opt-in)

The native subset bootstrap needs Linux x86-64, so it is not part
of the default run. Opt in either through the main suite:

```sh
ACHE_NATIVE=1 ./tests/run.sh
```

or directly:

```sh
./tests/native.sh
```

With `ACHE_NATIVE=1`, a skipped or incomplete native run fails
the suite instead of passing quietly. Run directly, `native.sh`
skips (exit 0) off Linux x86-64, so check for its
`PASS native fixed point: three identical generations` and
`ALL NATIVE TESTS PASS` lines rather than trusting the exit code
alone. If your change touches native code, this suite must pass;
otherwise say so in the pull request.

## Small steps

One small, verified step per commit. Keep each commit (and each
pull request) to a single change that can be reviewed and tested
on its own, with the tests green before you commit. Split
unrelated changes into separate commits and pull requests.

## Differential testing

Ache is self-hosting, so behavior is pinned by differential
tests, not by eyeballing output. If your change alters behavior,
add or update differential cases that hold the implementations to
each other:

- the C seed and the self-hosted compiler must agree
  byte-for-byte on stdout and stderr, with identical exit codes;
- the native backend and the C backend must agree the same way
  on the programs both can run.

A divergence is a bug in one side or the other; do not paper over
it by relaxing a comparison.

## Pull requests

- Summarize what changed and why, and link any related issue.
- State how you tested: `tests/run.sh` green, plus
  `tests/native.sh` (or `ACHE_NATIVE=1 ./tests/run.sh`) when
  native code was touched, and which differential cases you
  added or updated when behavior changed. Mark anything that
  does not apply as N/A rather than leaving it blank.
- Keep the executable bit on shell scripts (`tests/run.sh`,
  `tests/native.sh`, and any new `.sh` file): each must stay mode
  `100755` in the git index, and CI checks this. If it is ever
  lost, restore it with:

  ```sh
  git update-index --chmod=+x tests/run.sh
  ```

## Mirroring

Language semantics live in two places: the C seed (`seed/ache.c`)
and the self-hosted compiler (`compiler/*.ache`). A semantics
change is not done until both sides agree and the differential
tests prove it; land both sides in the same commit. Likewise, a
change to the `.acheb` module format updates `FORMAT.md` in the
same commit as the code.

## Commit messages

One line, lowercase `scope: subject`, stating the behavior or
invariant the commit establishes:

```text
seed: drop the drifted standalone lexer
tests: opt into the native suite with ACHE_NATIVE=1
check: diverging bodies satisfy definite return
```

## License

Ache is dual-licensed under MIT OR Apache-2.0, at the recipient's
option. Unless you explicitly state otherwise, a contribution
intentionally submitted for inclusion in Ache is licensed the
same way, with no additional terms.

## Security reports

Do not open a public issue or pull request describing a
vulnerability. Report it privately as described in
[SECURITY.md](SECURITY.md).
