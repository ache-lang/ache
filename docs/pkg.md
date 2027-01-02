# Package management

`tools/ache-pkg` is a small package manager. A package is a
directory with an `ache.toml` manifest and `.ache` sources.
There is no registry and there are no install scripts:
dependencies come from path or git sources, are vendored into
`.ache-deps/`, pinned with content hashes in `ache.lock`, and
linked by concatenation when you build.

- `init` scaffolds a package
- `fetch` resolves, vendors, and writes the lockfile
- `update` re-resolves and rewrites the lockfile
- `build` concatenates deps + entry, checks, emits C, compiles
- `verify` re-hashes vendored deps against the lockfile
- `tree` prints the locked dependency graph

Only `fetch` and `update` can touch the network or rewrite
`ache.lock`, and only for git dependencies. `build` and
`verify` are fully offline and read-only with respect to the
lock: they consume `ache.toml`, `ache.lock`, and the vendored
tree exactly as fetched.

## Quickstart

```sh
tools/ache-pkg init myapp
cd myapp
# edit ache.toml to add dependencies, then:
../tools/ache-pkg fetch
../tools/ache-pkg build
./target/myapp
```

```text
myapp/
  ache.toml
  ache.lock
  src/main.ache
  .ache-deps/      vendored dependencies
  target/          concatenated unit, generated C, binary
```

Add `/.ache-deps/` and `/target/` to your `.gitignore`; both
are regenerated from `ache.toml` + `ache.lock`. Commit
`ache.lock`.

## Manifest reference

```toml
[package]
name = "myapp"           # ^[a-z][a-z0-9_]{0,63}$
version = "0.1.0"        # strict SemVer X.Y.Z
entry = "src/main.ache"  # optional; see below

[dependencies]
liba = { path = "../liba" }
libg = { git = "https://github.com/x/libg", tag = "v0.3.0" }
libh = { git = "git@github.com:x/libh.git", branch = "main" }
libi = { git = "file:///srv/libi", rev = "9f2c1ab..." }
```

- Duplicate keys anywhere are errors, never first- or
  last-wins: in `ache.toml` (including inline tables), in
  `ache.lock`, and in the `.ache-vendor.json` marker.
- Unknown keys anywhere are errors. A bare-string dependency
  (`liba = "1.0"`) is an error; there is no registry yet.
- Each dependency has exactly one source: `path` XOR `git`.
  Git dependencies require exactly one of `rev`, `tag`,
  `branch` — no implicit default branch.
- The dependency key must equal the dependency's own
  `package.name`. No renaming in this version.
- `entry` defaults to `src/main.ache` (then `main.ache`) for
  the root package and `src/lib.ache` (then `lib.ache`) for
  dependencies. It must be a relative `.ache` path inside the
  package.
- Git URLs may be `https://`, `ssh://`, `git://`, `file://`,
  or `user@host:path`. Credentials embedded in URLs and other
  transports (such as `ext::`) are rejected.
- One version per name across the whole graph: the same name
  reached from two different sources is a hard error, as is a
  dependency cycle.

## Commands

- `ache-pkg init [path] [--name NAME]` — scaffold `ache.toml`
  and `src/main.ache`. Refuses to overwrite an existing
  manifest.
- `ache-pkg fetch [--locked]` — resolve the graph, vendor
  every dependency into `.ache-deps/<name>/`, write
  `ache.lock`. `--locked` fails instead of updating the lock.
- `ache-pkg update` — re-resolve the graph, re-vendor, and
  rewrite `ache.lock`. With `fetch`, the only command allowed
  to touch the network or mutate the lock.
- `ache-pkg build [-o OUT] [--locked]` — offline; never
  fetches and never rewrites the lock (`--locked` is accepted
  for compatibility and changes nothing). Verifies the vendored
  tree against the lock, then concatenates dependency entries
  in topological
  order with the root entry last into `target/<name>.ache`,
  run the checker, then `ache build` to `target/<name>` or `OUT`.
- `ache-pkg verify` — offline; re-hash every vendored
  dependency and compare with `ache.lock`; flag missing,
  tampered, or extra entries. Read-only.
- `ache-pkg tree` — print the locked graph.

Exit codes follow the seed: 0 ok, 1 manifest/integrity/source
error, 2 usage/IO error.

Environment: `ACHE_BIN` points at the ache checker binary
(default `<repo>/bootstrap/ache-linux-x86_64`, then `./ache`,
then `ache` on `PATH`).

## Lockfile

`ache.lock` is generated JSON; do not edit it by hand. Each
package entry pins name, version, source, the full resolved
git commit (for git deps; never a branch, tag, or abbreviated
rev), a SHA-256 content hash over the
vendored payload (`ache.toml` plus `**/*.ache` outside
`tests/` and `examples/`, CRLF normalized), and its dependency
names. Same manifest and resolutions produce a byte-identical
lock on any machine: sorted entries, no timestamps, no
absolute paths.

`fetch` and `update` rewrite the lock; `fetch --locked`
fails if it would change. `build` (with or without
`--locked`) and `verify` never rewrite it and fail if the
manifest, lock, and vendored tree disagree — that is the CI
mode. A checksum mismatch is never auto-repaired by
`verify`; re-run `fetch` to re-vendor, and review the lock
diff — the lock is the trust boundary, so a tampered lock
plus matching vendor tree verifies clean. That part is code
review's job.

## Vendoring

`.ache-deps/<name>/` holds a copy of the dependency payload
plus a `.ache-vendor.json` marker recording source, commit,
and checksum. Copies, never symlinks; symlinks inside a
package are rejected. Fetch stages each dependency and swaps
it into place, and prunes stale dependencies only when the
marker proves the tool owns the directory — an unmarked
directory is yours and is never deleted (verify flags it).

## Offline

`fetch` once while online; afterwards `build`, `build
--locked`, and `verify` run fully offline from `.ache-deps/` +
`ache.lock` — the original path or git sources may be gone
entirely. Builds never download anything and never mutate the
lock; if the locked tree is missing or disagrees with the
manifest, build fails and tells you to run `fetch`.

## Limits

- No registry, no version ranges, no renaming, no dev
  dependencies, no build scripts (deliberately: fetching a
  package never runs its code).
- Linking is concatenation into one global namespace, so
  top-level names must not collide across packages, and only
  the root package may define `main`. Dependency entries
  concatenate before dependents, which is the order global
  initializers run in.
- Submodules are not fetched. Git `rev` fetch falls back to a
  full clone; very large histories are slow.
- The tool is Python 3.11+ (for `tomllib`) and shells out to
  `git` and the Ache compiler. `verify` is also ported to
  Ache as `tools/pkg-verify.ache` (build it with
  `ache build tools/pkg-verify.ache`, run it with no
  arguments in the package directory): same offline
  contract, checks, messages, and exit codes, with a few
  documented fail-closed divergences in its header. The
  remaining commands stay Python for now; they are the
  ones that touch the network, rewrite the lock, or shell
  out to the compiler.
