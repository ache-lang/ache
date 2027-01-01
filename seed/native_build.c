/* Native compiler for `ache build`. Generated from the assembled
   native sources (compiler/check.ache, compiler/elf.ache,
   compiler/native/lower.ache, compiler/native/cli.ache) by
   emit-c; the C entry point is renamed so the seed can call it.
   Do not edit by hand. tests/native.sh checks this file against
   a fresh emit-c of those sources.
*/
#ifndef _XOPEN_SOURCE
#define _XOPEN_SOURCE 700
#endif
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
/* Legal Ache can look like a C bug: x == x is a valid
   comparison, a baseless recursive function is dead
   code until called, and an equality condition is
   emitted parenthesised like every other operator,
   which clang reads as a mistyped assignment.
   Generated C must stay -Werror clean
   for every program check accepts, so silence exactly
   those warnings here. */
#if defined(__GNUC__)
#pragma GCC diagnostic ignored "-Wtautological-compare"
#endif
#if defined(__clang__) || (defined(__GNUC__) && __GNUC__ >= 12)
#pragma GCC diagnostic ignored "-Winfinite-recursion"
#endif
#if defined(__clang__)
#pragma GCC diagnostic ignored "-Wself-assign"
#pragma GCC diagnostic ignored "-Wparentheses-equality"
#endif
/* Every runtime allocation is checked: an unchecked NULL
   from malloc/realloc/calloc segfaults on first write, and
   the SIGSEGV guard below would misreport it as stack
   overflow. The macros route the whole prelude through the
   checked wrappers (user names are mangled ache_*, so they
   cannot collide), and a future allocation site cannot
   forget the check. Zero sizes round up: realloc(p, 0) may
   return NULL on success, which is not out of memory. The
   unchecked allocations are ache_try_malloc and
   ache_try_realloc, where a fallback exists: sort's
   auxiliary buffer falls back to qsort, a buffer shrink
   keeps the old buffer, and mkdir_all returns false. */
static void* ache_xmalloc(size_t n) {
  void* p = malloc(n ? n : 1);
  if (!p) { fprintf(stderr, "out of memory\n"); exit(1); }
  return p;
}
static void* ache_xcalloc(size_t n, size_t sz) {
  void* p = calloc(n ? n : 1, sz ? sz : 1);
  if (!p) { fprintf(stderr, "out of memory\n"); exit(1); }
  return p;
}
static void* ache_xrealloc(void* p, size_t n) {
  void* r = realloc(p, n ? n : 1);
  if (!r) { fprintf(stderr, "out of memory\n"); exit(1); }
  return r;
}
static void* ache_try_malloc(size_t n) {
  return malloc(n ? n : 1);
}
static void* ache_try_realloc(void* p, size_t n) {
  return realloc(p, n ? n : 1);
}
#define malloc ache_xmalloc
#define calloc ache_xcalloc
#define realloc ache_xrealloc
/* Deep recursion must fail with a diagnostic, not a bare SIGSEGV.
   The handler runs on an alternate stack because the main stack is
   exhausted by definition when it fires; write/_exit are the only
   async-signal-safe calls it needs. */
static char ache_alt_stack[65536];
static void ache_stack_overflow(int sig) {
  (void)sig;
  const char msg[] = "stack overflow\n";
  ssize_t ignored = write(2, msg, sizeof(msg) - 1);
  (void)ignored;
  _exit(1);
}
static void ache_install_stack_guard(void) {
  stack_t ss;
  ss.ss_sp = ache_alt_stack;
  ss.ss_size = sizeof(ache_alt_stack);
  ss.ss_flags = 0;
  if (sigaltstack(&ss, NULL) != 0) return;
  struct sigaction sa;
  memset(&sa, 0, sizeof(sa));
  sa.sa_handler = ache_stack_overflow;
  sigemptyset(&sa.sa_mask);
  sa.sa_flags = SA_ONSTACK;
  sigaction(SIGSEGV, &sa, NULL);
}
/* Error messages quote paths and map keys, which may carry
   raw control bytes (ESC/BEL/CR from an argv path or a
   string value) that a terminal would obey -- OSC 52
   clipboard writes included. Escape C0 controls and DEL
   as \xNN at display time only, like the compiler's own
   diagnostics; bytes >= 0x80 pass through so UTF-8 names
   stay readable. The value itself is untouched. */
static void ache_fprint_escaped(FILE* f, const char* s) {
  for (const unsigned char* p = (const unsigned char*)s; *p; p++) {
    if (*p < 0x20 || *p == 0x7f) fprintf(f, "\\x%02x", *p);
    else fputc(*p, f);
  }
}
static int ache_argc; static char **ache_argv;
static __attribute__((unused)) int64_t ache_arg_count(void) { return ache_argc; }
static __attribute__((unused)) const char* ache_arg(int64_t i) {
  if (i < 0 || i >= ache_argc) { fprintf(stderr, "arg index out of bounds\n"); exit(1); }
  return ache_argv[i];
}
/* /dev/stdin, /dev/stdout and /dev/stderr name the standard
   streams themselves, not new files: reopening /dev/stdin skips
   whatever read_line already buffered, and a second FILE* on
   stdout overwrites print output when redirected to a file.
   The wrong direction is refused instead of truncating the
   input file or rereading the output one. Writing stderr
   flushes stdout first, like eprint, so the two keep program
   order when both are redirected to one file. */
static FILE* ache_open_read(const char* path) {
  if (!strcmp(path, "/dev/stdin")) { fflush(stdout); return stdin; }
  if (!strcmp(path, "/dev/stdout") || !strcmp(path, "/dev/stderr")) return NULL;
  return fopen(path, "rb");
}
static FILE* ache_open_write(const char* path, const char* mode) {
  if (!strcmp(path, "/dev/stdout")) return stdout;
  if (!strcmp(path, "/dev/stderr")) { fflush(stdout); return stderr; }
  if (!strcmp(path, "/dev/stdin")) return NULL;
  return fopen(path, mode);
}
static int ache_close_stream(FILE* f) {
  if (f == stdin) { clearerr(f); return 0; }
  if (f == stdout || f == stderr) return fflush(f);
  return fclose(f);
}
static __attribute__((unused)) const char* ache_read_file(const char* path) {
  FILE* f = ache_open_read(path);
  if (!f) { fprintf(stderr, "cannot open "); ache_fprint_escaped(stderr, path); fprintf(stderr, "\n"); exit(2); }
  size_t cap = 8192, n = 0;
  char* buf = malloc(cap);
  /* Reading in 4KB chunks made a large file pay a fread per
     4KB plus a doubling realloc copy of everything read so
     far. Chunks are 64KB now, and the first time the buffer
     fills, a regular file is stat-ed once and the buffer
     presized to its size (capped, so a sparse or since-grown
     file cannot force a giant allocation; growth covers the
     rest). The stat is lazy and only a hint: a small file
     never pays for it, /dev/stdin, pipes and directories take
     the doubling path, and the bytes read decide the result.
     The presize leaves a chunk of slack so the final short
     fread does not trigger one last doubling copy, and an
     over-grown buffer is shrunk back, since strings are
     never freed and the slack would stay retained. */
  int sized = 0;
  for (;;) {
    if (cap - n < 4097) {
      size_t ncap = cap * 2;
      if (!sized) {
        sized = 1;
        struct stat st;
        if (stat(path, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0) {
          size_t want = st.st_size > 67108864 ? 67108865 : (size_t)st.st_size + 4097;
          if (want > ncap) ncap = want;
        }
      }
      while (ncap - n < 65537) ncap *= 2;
      cap = ncap; buf = realloc(buf, cap);
    }
    if (!buf) { ache_close_stream(f); exit(1); }
    size_t want = cap - n - 1;
    if (want > 65536) want = 65536;
    size_t r = fread(buf + n, 1, want, f);
    n += r;
    if (r < want) {
      if (ferror(f)) { fprintf(stderr, "cannot read "); ache_fprint_escaped(stderr, path); fprintf(stderr, "\n"); ache_close_stream(f); exit(2); }
      break;
    }
  }
  if (cap - n > 65537) { char* nb = ache_try_realloc(buf, n + 1); if (nb) buf = nb; }
  ache_close_stream(f);
  if (memchr(buf, 0, n)) { fprintf(stderr, "error: NUL byte in "); ache_fprint_escaped(stderr, path); fprintf(stderr, "\n"); exit(1); }
  buf[n] = 0; return buf;
}
static __attribute__((unused)) bool ache_write_file(const char* path, const char* data) {
  FILE* f = ache_open_write(path, "wb");
  if (!f) return false;
  size_t n = strlen(data);
  int ok = fwrite(data, 1, n, f) == n;
  return ache_close_stream(f) == 0 && ok;
}
static __attribute__((unused)) bool ache_append_file(const char* path, const char* data) {
  FILE* f = ache_open_write(path, "ab");
  if (!f) return false;
  size_t n = strlen(data);
  int ok = fwrite(data, 1, n, f) == n;
  return ache_close_stream(f) == 0 && ok;
}
/* env_get copies the value: env_set/env_unset may
   invalidate the pointer getenv returns, and Ache
   strings are immutable snapshots that are never
   freed (the length cache below relies on that). A
   missing variable reads as "", env_has tells it
   apart from set-but-empty. env_set replaces any
   existing value; an empty name or one containing
   '=' is false, never a trap, like write_file.
   env_unset of a missing variable is true (the
   variable is gone either way); an invalid name is
   false. Both affect only this process. */
static __attribute__((unused)) const char* ache_env_get(const char* name) {
  const char* v = getenv(name);
  if (!v) return "";
  size_t n = strlen(v);
  char* r = malloc(n + 1); memcpy(r, v, n + 1); return r;
}
static __attribute__((unused)) bool ache_env_has(const char* name) {
  return getenv(name) != NULL;
}
static __attribute__((unused)) bool ache_env_set(const char* name, const char* value) {
  return setenv(name, value, 1) == 0;
}
static __attribute__((unused)) bool ache_env_unset(const char* name) {
  return unsetenv(name) == 0;
}
/* cwd is a snapshot of the working directory, "" if it
   cannot be read (for example it was deleted); chdir
   changes it for this process and is false on any
   failure (missing, not a directory, empty), never a
   trap, like mkdir. Relative paths in the file
   builtins resolve against it. pid is this process's
   id, for log lines and per-process temp names. */
static __attribute__((unused)) const char* ache_cwd(void) {
  size_t cap = 256;
  for (;;) {
    char* buf = malloc(cap);
    if (getcwd(buf, cap)) return buf;
    int e = errno;
    free(buf);
    if (e != ERANGE || cap >= 1048576) return "";
    cap *= 2;
  }
}
static __attribute__((unused)) bool ache_chdir(const char* path) {
  return chdir(path) == 0;
}
static __attribute__((unused)) int64_t ache_pid(void) {
  return (int64_t)getpid();
}
/* Strings are immutable and never freed, so a length
   cache is sound; the s[n] check keeps it honest
   even if an address were ever reused. Without it, a
   byte_at loop over one string is quadratic (strlen per
   call) -- the self-hosted lexer hit exactly that. 64
   direct-mapped slots, because one entry thrashes as
   soon as two long strings alternate (len(slice(...))
   in a scan, byte_at over two buffers). */
static const char* ache_len_cs[64]; static int64_t ache_len_cn[64];
static size_t ache_len_slot(const char* s) {
  return (size_t)(((uintptr_t)s * 0x9E3779B97F4A7C15ULL) >> 58);
}
/* Producers that already know the length they just built
   record it here, so the next len/byte_at/strcat on the
   result does not rescan it. In a s += x builder loop that
   rescan is a second quadratic pass over the prefix (the
   copy is the first), and join would otherwise strlen every
   part twice. Only remember a finished, never-realloc'd
   buffer whose length is its strlen. */
static void ache_len_remember(const char* s, int64_t n) {
  size_t h = ache_len_slot(s); ache_len_cs[h] = s; ache_len_cn[h] = n;
}
static __attribute__((unused)) int64_t ache_str_len(const char* s) {
  size_t h = ache_len_slot(s);
  if (s == ache_len_cs[h] && s[ache_len_cn[h]] == 0 && (ache_len_cn[h] == 0 || s[ache_len_cn[h] - 1] != 0)) return ache_len_cn[h];
  ache_len_cs[h] = s; ache_len_cn[h] = (int64_t)strlen(s); return ache_len_cn[h];
}
/* The optimizer barriers in byte_at/slice hide the
   index from constant propagation: byte_at("ab", 5)
   is a runtime trap, but inlined into main the
   compiler proves s[5] out of bounds and -Werror
   array-bounds rejects generated C for a program
   check accepted. The trap below is the diagnostic;
   the barrier only stops the compiler pre-empting it. */
static __attribute__((unused)) int64_t ache_byte_at(const char* s, int64_t i) {
  __asm__ volatile("" : "+r"(i));
  if (i < 0 || i >= ache_str_len(s)) { fprintf(stderr, "byte index out of bounds\n"); exit(1); }
  return (unsigned char)s[i];
}
/* A no-op string operation hands its input back instead of
   copying it: strings are immutable and never freed, so
   sharing is unobservable (== compares contents, there is
   no identity to observe), while a fresh copy per call is
   retained forever. slice, trim, trim_chars, case,
   replace, repeat and strcat all do this. */
static __attribute__((unused)) const char* ache_slice(const char* s, int64_t a, int64_t b) {
  __asm__ volatile("" : "+r"(a), "+r"(b));
  int64_t n = ache_str_len(s);
  if (a < 0 || b < a || b > n) { fprintf(stderr, "slice out of bounds\n"); exit(1); }
  if (a == 0 && b == n) return s;
  if (a == b) return "";
  char* r = malloc(b - a + 1); memcpy(r, s + a, b - a); r[b - a] = 0;
  ache_len_remember(r, b - a); return r;
}
/* A program that produced output but could not deliver it
   (full disk, closed pipe) has not succeeded: main returns
   through ache_finish, which flushes both streams and
   reports a write failure as exit 2 instead of 0 with the
   output silently lost. fflush catches output still in the
   buffer, ferror catches a write that already failed
   mid-stream; errno is cleared first so the message never
   names a stale error from an unrelated call. main ignores
   SIGPIPE/SIGXFSZ so a closed pipe or a file-size
   limit arrives here as a write error instead of
   killing the process before it can report. */
static __attribute__((unused)) int ache_finish(void) {
  int rc = 0;
  errno = 0;
  if (fflush(stdout) != 0 || ferror(stdout)) {
    fprintf(stderr, "stdout: write failed: %s\n", strerror(errno ? errno : EIO));
    rc = 2;
  }
  if (fflush(stderr) != 0 || ferror(stderr)) rc = 2;
  return rc;
}
/* An exit code whose low byte is 0 is reported to the
   parent as success, however it was spelled (0, 256,
   4294967296): it goes through ache_finish so a failed
   flush turns it into 2. A nonzero code is kept as-is. */
static __attribute__((unused)) int ache_finish_code(int64_t code) {
  int c = (int)code;
  if ((c & 0xFF) == 0) { int f = ache_finish(); if (f) return f; }
  return c;
}
static __attribute__((unused, noreturn)) void ache_exit(int64_t code) {
  exit(ache_finish_code(code));
}
static __attribute__((unused)) int64_t ache_div(int64_t a, int64_t b) {
  if (!b) { fprintf(stderr, "division by zero\n"); exit(1); }
  if (a == INT64_MIN && b == -1) { fprintf(stderr, "division overflow\n"); exit(1); }
  return a / b;
}
static __attribute__((unused)) int64_t ache_mod(int64_t a, int64_t b) {
  if (!b) { fprintf(stderr, "division by zero\n"); exit(1); }
  if (a == INT64_MIN && b == -1) return 0;
  return a % b;
}
static __attribute__((unused)) int64_t ache_shl(int64_t a, int64_t b) {
  if (b < 0 || b > 63) { fprintf(stderr, "shift count out of range\n"); exit(1); }
  return (int64_t)((uint64_t)a << b);
}
static __attribute__((unused)) int64_t ache_shr(int64_t a, int64_t b) {
  if (b < 0 || b > 63) { fprintf(stderr, "shift count out of range\n"); exit(1); }
  return a >> b;
}
typedef struct { const char** keys; uint64_t* hashes; int64_t* vals; int64_t len, cap; } AcheMap;
static uint64_t ache_hash_seed(void) {
  static uint64_t seed; static int ready;
  if (!ready) {
    ready = 1;
    const char* e = getenv("ACHE_HASH_SEED");
    if (e && *e) seed = strtoull(e, 0, 0);
    else {
      FILE* f = fopen("/dev/urandom", "rb");
      if (f) { if (fread(&seed, 1, sizeof seed, f) != sizeof seed) seed = 0; fclose(f); }
      if (!seed) seed = (uint64_t)time(0) * 0x9e3779b97f4a7c15ULL ^ (uint64_t)getpid() << 32 ^ (uintptr_t)&seed;
    }
  }
  return seed;
}
/* Hashing is a serial byte loop, so a long key costs
   microseconds per lookup -- and the common shapes pay
   it repeatedly: the same key object looked up in a
   loop, and map_has immediately followed by map_get
   with the same string. Strings are immutable
   and never freed, so a pointer-keyed cache is sound
   for the same reason the length cache above is: 64
   direct-mapped slots, because a few hot keys alternate.
   Each map also stores its keys' hashes, so growing
   never rehashes a key and a probe only strcmp's a
   slot whose hash matches (or the identical string
   object, which needs no comparison at all). */
static uint64_t ache_hash(const char* s) {
  static const char* cs[64]; static uint64_t ch[64];
  size_t slot = (size_t)(((uintptr_t)s * 0x9E3779B97F4A7C15ULL) >> 58);
  if (s == cs[slot]) return ch[slot];
  uint64_t h = 14695981039346656037ULL ^ ache_hash_seed();
  const char* p = s;
  while (*p) { h ^= (unsigned char)*p++; h *= 1099511628211ULL; }
  h ^= h >> 33; h *= 0xff51afd7ed558ccdULL;
  h ^= h >> 33; h *= 0xc4ceb9fe1a85ec53ULL;
  h ^= h >> 33;
  cs[slot] = s; ch[slot] = h; return h;
}
static __attribute__((unused)) AcheMap* ache_map_new(void) {
  AcheMap* m = malloc(sizeof(AcheMap)); m->cap = 16; m->len = 0;
  m->keys = calloc(m->cap, sizeof(char*)); m->hashes = calloc(m->cap, sizeof(uint64_t)); m->vals = calloc(m->cap, sizeof(int64_t));
  return m;
}
static void ache_map_grow(AcheMap* m) {
  int64_t ocap = m->cap; const char** okeys = m->keys; uint64_t* ohashes = m->hashes; int64_t* ovals = m->vals;
  m->cap *= 2; m->keys = calloc(m->cap, sizeof(char*)); m->hashes = calloc(m->cap, sizeof(uint64_t)); m->vals = calloc(m->cap, sizeof(int64_t)); m->len = 0;
  for (int64_t i = 0; i < ocap; i++) if (okeys[i]) {
    uint64_t h = ohashes[i] & (uint64_t)(m->cap - 1);
    while (m->keys[h]) h = (h + 1) & (uint64_t)(m->cap - 1);
    m->keys[h] = okeys[i]; m->hashes[h] = ohashes[i]; m->vals[h] = ovals[i]; m->len++;
  }
  free((void*)okeys); free(ohashes); free(ovals);
}
static __attribute__((unused)) void ache_map_set(AcheMap* m, const char* k, int64_t v) {
  uint64_t hash = ache_hash(k);
  uint64_t h = hash & (uint64_t)(m->cap - 1);
  while (m->keys[h] && m->keys[h] != k && (m->hashes[h] != hash || strcmp(m->keys[h], k))) h = (h + 1) & (uint64_t)(m->cap - 1);
  if (m->keys[h]) { m->vals[h] = v; return; }
  if ((m->len + 1) * 10 > m->cap * 7) {
    ache_map_grow(m);
    h = hash & (uint64_t)(m->cap - 1);
    while (m->keys[h]) h = (h + 1) & (uint64_t)(m->cap - 1);
  }
  m->keys[h] = k; m->hashes[h] = hash; m->len++; m->vals[h] = v;
}
static __attribute__((unused)) bool ache_map_has(AcheMap* m, const char* k) {
  uint64_t hash = ache_hash(k);
  uint64_t h = hash & (uint64_t)(m->cap - 1);
  while (m->keys[h]) { if (m->keys[h] == k || (m->hashes[h] == hash && !strcmp(m->keys[h], k))) return true; h = (h + 1) & (uint64_t)(m->cap - 1); }
  return false;
}
static __attribute__((unused)) int64_t ache_map_get(AcheMap* m, const char* k) {
  uint64_t hash = ache_hash(k);
  uint64_t h = hash & (uint64_t)(m->cap - 1);
  while (m->keys[h]) { if (m->keys[h] == k || (m->hashes[h] == hash && !strcmp(m->keys[h], k))) return m->vals[h]; h = (h + 1) & (uint64_t)(m->cap - 1); }
  fprintf(stderr, "key not found: "); ache_fprint_escaped(stderr, k); fprintf(stderr, "\n"); exit(1);
}
/* map_get_or is map_get with a fallback instead of the
   missing-key trap, in one probe: counting is
   map_set(m, k, map_get_or(m, k, 0) + 1) without hashing
   the key twice for a map_has/map_get pair. The default is
   an ordinary argument, evaluated by the caller. */
static __attribute__((unused)) int64_t ache_map_get_or(AcheMap* m, const char* k, int64_t dflt) {
  uint64_t hash = ache_hash(k);
  uint64_t h = hash & (uint64_t)(m->cap - 1);
  while (m->keys[h]) { if (m->keys[h] == k || (m->hashes[h] == hash && !strcmp(m->keys[h], k))) return m->vals[h]; h = (h + 1) & (uint64_t)(m->cap - 1); }
  return dflt;
}
static __attribute__((unused)) int64_t ache_map_len(AcheMap* m) { return m->len; }
/* map_remove deletes by backward shift (Knuth 6.4R): the table
   has no tombstones, so an entry after the hole whose probe chain
   crosses it must slide back, or later lookups would stop at the
   hole and miss it. Returns whether the key was present. */
static __attribute__((unused)) bool ache_map_remove(AcheMap* m, const char* k) {
  int64_t mask = m->cap - 1;
  int64_t h = (int64_t)(ache_hash(k) & (uint64_t)mask);
  while (m->keys[h]) { if (!strcmp(m->keys[h], k)) break; h = (h + 1) & mask; }
  if (!m->keys[h]) return false;
  int64_t hole = h;
  for (;;) {
    m->keys[hole] = 0; m->vals[hole] = 0; m->hashes[hole] = 0;
    int64_t j = hole;
    for (;;) {
      j = (j + 1) & mask;
      if (!m->keys[j]) { m->len--; return true; }
      int64_t home = (int64_t)(m->hashes[j] & (uint64_t)mask);
      /* j moves into the hole iff its probe chain from home to j
         crosses the hole, i.e. home is not cyclically in (hole, j]. */
      if (((home - hole) & mask) == 0 || ((home - hole) & mask) > ((j - hole) & mask)) {
        m->keys[hole] = m->keys[j]; m->vals[hole] = m->vals[j]; m->hashes[hole] = m->hashes[j];
        hole = j;
        break;
      }
    }
  }
}
typedef struct { int64_t *data; int64_t len, cap; } AcheArray;
static __attribute__((unused)) const char* ache_join(AcheArray* a, const char* sep) {
  size_t total = 1, sl = strlen(sep);
  for (int64_t i = 0; i < a->len; i++) {
    size_t n = strlen((const char*)(uintptr_t)a->data[i]);
    if (sl > SIZE_MAX - total || n > SIZE_MAX - total - sl) { fprintf(stderr, "join: result too large\n"); exit(1); }
    total += n + sl;
  }
  char* r = malloc(total); size_t off = 0;
  for (int64_t i = 0; i < a->len; i++) {
    if (i) { memcpy(r + off, sep, sl); off += sl; }
    const char* s = (const char*)(uintptr_t)a->data[i]; size_t n = strlen(s);
    memcpy(r + off, s, n); off += n;
  }
  r[off] = 0; ache_len_remember(r, (int64_t)off); return r;
}
/* split/fields copy the input once and terminate each part
   in place in that copy: strings are immutable and never
   freed, so parts sharing one buffer is unobservable, and
   a part cannot outlive-or-outretain anything the input
   did not already retain. One allocation replaces one per
   part (20000 parts: ~4M small mallocs per 200 splits). */
static __attribute__((unused)) AcheArray* ache_split(const char* s, const char* sep) {
  AcheArray* a = malloc(sizeof(AcheArray)); a->len = 0; a->cap = 8; a->data = malloc(sizeof(int64_t) * a->cap);
  if (!s[0]) return a;
  size_t sl = strlen(sep);
  char* buf = malloc(strlen(s) + 1); strcpy(buf, s);
  char* p = buf;
  for (;;) { char* q = sl ? strstr(p, sep) : 0;
    ache_len_remember(p, q ? (int64_t)(q - p) : (int64_t)strlen(p));
    if (a->len == a->cap) { a->cap *= 2; a->data = realloc(a->data, sizeof(int64_t) * a->cap); }
    a->data[a->len++] = (int64_t)(uintptr_t)p;
    if (!q) break;
    *q = 0; p = q + sl; }
  return a;
}
static __attribute__((unused)) AcheArray* ache_fields(const char* s) {
  AcheArray* a = malloc(sizeof(AcheArray)); a->len = 0; a->cap = 8; a->data = malloc(sizeof(int64_t) * a->cap);
  char* buf = malloc(strlen(s) + 1); strcpy(buf, s);
  char* p = buf;
  for (;;) { while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    if (!*p) break;
    char* q = p;
    while (*q && *q != ' ' && *q != '\t' && *q != '\n' && *q != '\r') q++;
    ache_len_remember(p, (int64_t)(q - p));
    if (a->len == a->cap) { a->cap *= 2; a->data = realloc(a->data, sizeof(int64_t) * a->cap); }
    a->data[a->len++] = (int64_t)(uintptr_t)p;
    if (!*q) break;
    *q = 0; p = q + 1; }
  return a;
}
/* lines splits read_file-shaped text on LF: a trailing LF ends
   the last line instead of starting an empty one, a CR at the
   end of a line is dropped (CRLF files), and "" has no lines.
   A CR anywhere else is content, not a line break. */
static __attribute__((unused)) AcheArray* ache_lines(const char* s) {
  AcheArray* a = malloc(sizeof(AcheArray)); a->len = 0; a->cap = 8; a->data = malloc(sizeof(int64_t) * a->cap);
  const char* p = s;
  while (*p) {
    const char* q = strchr(p, '\n');
    size_t n = q ? (size_t)(q - p) : strlen(p);
    if (n && p[n - 1] == '\r') n--;
    char* part = malloc(n + 1); memcpy(part, p, n); part[n] = 0;
    ache_len_remember(part, (int64_t)n);
    if (a->len == a->cap) { a->cap *= 2; a->data = realloc(a->data, sizeof(int64_t) * a->cap); }
    a->data[a->len++] = (int64_t)(uintptr_t)part;
    if (!q) break;
    p = q + 1;
  }
  return a;
}
static int ache_key_cmp(const void* a, const void* b) {
  return strcmp((const char*)(uintptr_t)*(const int64_t*)a, (const char*)(uintptr_t)*(const int64_t*)b);
}
/* Sorting strings through qsort paid a strcmp -- two pointer
   chases and a byte loop -- for every comparison, even when the
   first bytes already decide. Large arrays are decorated with
   their first eight bytes packed big-endian (zero-padded past
   the terminator; strings hold no NUL, so the padding sorts
   exactly where strcmp would stop) and radix-sorted on that
   key, six 11-bit passes like the int sort. A run sharing all
   eight bytes is sorted on the next eight, recursively, so a
   long common prefix (paths, prefixed keys) costs one pass per
   chunk instead of a strcmp rescan per comparison; only a run
   too small to redecorate, or past the chunk limit, falls back
   to strcmp. Small arrays keep the plain qsort: the decoration
   buffers are not worth allocating for them. Equal strings may
   swap places, which nothing can observe -- string equality is
   by content. */
typedef struct { uint64_t key; const char* s; } AcheStrKey;
static uint64_t ache_str_prefix(const char* s) {
  uint64_t k = 0;
  for (int i = 0; i < 8; i++) {
    k = (k << 8) | (unsigned char)s[i];
    if (!s[i]) { k <<= 8 * (7 - i); break; }
  }
  return k;
}
static int ache_str_key_cmp(const void* pa, const void* pb) {
  const AcheStrKey* a = pa; const AcheStrKey* b = pb;
  if (a->key != b->key) return a->key < b->key ? -1 : 1;
  return strcmp(a->s, b->s);
}
static void ache_sort_str_keys(AcheStrKey* ks, AcheStrKey* tmp,
                               size_t* counts, int64_t len, int64_t off) {
  /* Bits that never vary -- a common prefix's bytes -- need no
     pass: their digit is the same for every key, so the pass
     would scatter the run onto itself. */
  uint64_t any = 0, all = ~(uint64_t)0;
  for (int64_t i = 0; i < len; i++) { any |= ks[i].key; all &= ks[i].key; }
  uint64_t varying = any ^ all;
  AcheStrKey* src = ks; AcheStrKey* dst = tmp;
  for (int pass = 0; pass < 6; pass++) {
    int shift = pass * 11;
    if (!((varying >> shift) & 0x7ff)) continue;
    for (int i = 0; i < 2048; i++) counts[i] = 0;
    for (int64_t i = 0; i < len; i++) counts[(src[i].key >> shift) & 0x7ff]++;
    size_t sum = 0;
    for (int i = 0; i < 2048; i++) { size_t c = counts[i]; counts[i] = sum; sum += c; }
    for (int64_t i = 0; i < len; i++) dst[counts[(src[i].key >> shift) & 0x7ff]++] = src[i];
    AcheStrKey* swap = src; src = dst; dst = swap;
  }
  if (src != ks) memcpy(ks, src, sizeof(AcheStrKey) * (size_t)len);
  int64_t i = 0;
  while (i < len) {
    int64_t j = i + 1;
    while (j < len && ks[j].key == ks[i].key) j++;
    if (j - i > 1) {
      if (j - i >= 512 && off < 4096 && (ks[i].key & 0xff)) {
        /* Step chunk by chunk while every key in the run is
           still identical, redecorating and checking in one
           scan; a chunk that ends every string means the run
           is one repeated string, already in order. */
        int64_t noff = off;
        for (;;) {
          noff += 8;
          uint64_t any = 0, all = ~(uint64_t)0;
          for (int64_t k = i; k < j; k++) {
            ks[k].key = ache_str_prefix(ks[k].s + noff);
            any |= ks[k].key; all &= ks[k].key;
          }
          if ((any ^ all) || noff >= 4096) break;
          if (!(ks[i].key & 0xff)) { noff = -1; break; }
        }
        if (noff >= 0) ache_sort_str_keys(ks + i, tmp + i, counts, j - i, noff);
      } else {
        /* A large run of one repeated string is already in
           order; one adjacent scan proves it cheaper than a
           qsort of equal keys. The scan breaks at the first
           differing pair, so a mixed run pays almost nothing. */
        int equal = j - i >= 512;
        for (int64_t k = i + 1; equal && k < j; k++)
          if (strcmp(ks[k - 1].s, ks[k].s)) equal = 0;
        if (!equal) qsort(ks + i, (size_t)(j - i), sizeof(AcheStrKey), ache_str_key_cmp);
      }
    }
    i = j;
  }
}
static void ache_sort_str_array(AcheArray* a) {
  if (a->len < 512 || (uint64_t)a->len > SIZE_MAX / sizeof(AcheStrKey)) {
    if (a->len > 1) qsort(a->data, (size_t)a->len, sizeof(int64_t), ache_key_cmp);
    return;
  }
  AcheStrKey* ks = ache_try_malloc(sizeof(AcheStrKey) * (size_t)a->len);
  AcheStrKey* tmp = ache_try_malloc(sizeof(AcheStrKey) * (size_t)a->len);
  size_t* counts = ache_try_malloc(sizeof(size_t) * 2048);
  if (!ks || !tmp || !counts) { free(ks); free(tmp); free(counts); qsort(a->data, (size_t)a->len, sizeof(int64_t), ache_key_cmp); return; }
  for (int64_t i = 0; i < a->len; i++) {
    ks[i].s = (const char*)(uintptr_t)a->data[i];
    ks[i].key = ache_str_prefix(ks[i].s);
  }
  uint64_t any = 0, all = ~(uint64_t)0;
  for (int64_t i = 0; i < a->len; i++) { any |= ks[i].key; all &= ks[i].key; }
  if (any == all) {
    /* Every string shares the first chunk (a long common
       prefix): the decorated sort has nothing to gain over
       strcmp qsort on the plain array, whose elements are
       half the size. One repeated string is already sorted. */
    int equal = 1;
    for (int64_t i = 1; equal && i < a->len; i++)
      if (strcmp(ks[i - 1].s, ks[i].s)) equal = 0;
    free(ks); free(tmp); free(counts);
    if (!equal) qsort(a->data, (size_t)a->len, sizeof(int64_t), ache_key_cmp);
    return;
  }
  ache_sort_str_keys(ks, tmp, counts, a->len, 0);
  for (int64_t i = 0; i < a->len; i++) a->data[i] = (int64_t)(uintptr_t)ks[i].s;
  free(ks); free(tmp); free(counts);
}
static __attribute__((unused)) AcheArray* ache_map_keys(AcheMap* m) {
  AcheArray* a = malloc(sizeof(AcheArray)); a->len = 0; a->cap = m->len > 8 ? m->len : 8; a->data = malloc(sizeof(int64_t) * a->cap);
  for (int64_t i = 0; i < m->cap; i++) if (m->keys[i]) a->data[a->len++] = (int64_t)(uintptr_t)m->keys[i];
  ache_sort_str_array(a);
  return a;
}
/* slice on an array copies the half-open range [a, b) into a
   fresh array, mirroring string slice: the same bounds trap
   ("slice out of bounds"), an empty range at either end is
   fine, and the result is independent of the source, so it
   may be bound mutably even when the source is immutable,
   like copy(). The barrier hides constant bounds from the C
   compiler, like ache_slice: slice([1, 2], 0, 5) is a
   runtime trap, not a -Werror rejection. */
static __attribute__((unused)) AcheArray* ache_slice_array(AcheArray* arr, int64_t a, int64_t b) {
  __asm__ volatile("" : "+r"(a), "+r"(b));
  if (a < 0 || b < a || b > arr->len) { fprintf(stderr, "slice out of bounds\n"); exit(1); }
  AcheArray* r = malloc(sizeof(AcheArray)); r->len = b - a;
  r->cap = r->len > 8 ? r->len : 8;
  r->data = malloc(sizeof(int64_t) * r->cap);
  memcpy(r->data, arr->data + a, sizeof(int64_t) * r->len);
  return r;
}
static __attribute__((unused)) AcheArray* ache_copy_array(AcheArray* a) {
  AcheArray* r = malloc(sizeof(AcheArray)); r->len = a->len;
  r->cap = a->len > 8 ? a->len : 8;
  r->data = malloc(sizeof(int64_t) * r->cap);
  memcpy(r->data, a->data, sizeof(int64_t) * a->len);
  return r;
}
static __attribute__((unused)) AcheMap* ache_copy_map(AcheMap* m) {
  AcheMap* r = malloc(sizeof(AcheMap)); r->cap = m->cap; r->len = m->len;
  r->keys = calloc(r->cap, sizeof(char*)); r->vals = calloc(r->cap, sizeof(int64_t)); r->hashes = calloc(r->cap, sizeof(uint64_t));
  memcpy(r->keys, m->keys, sizeof(char*) * m->cap);
  memcpy(r->vals, m->vals, sizeof(int64_t) * m->cap); memcpy(r->hashes, m->hashes, sizeof(uint64_t) * m->cap);
  return r;
}
static __attribute__((unused)) const char* ache_copy_string(const char* s) {
  size_t n = strlen(s); char* r = malloc(n + 1);
  memcpy(r, s, n + 1); return r;
}
/* map_values pairs with map_keys: the values in sorted-key
   order, so map_keys(m)[i] and map_values(m)[i] are one entry.
   The map has no insertion order to expose (hash order would
   leak the per-process seed), and the snapshot array is
   unaffected by later map_set calls. */
static __attribute__((unused)) AcheArray* ache_map_values(AcheMap* m) {
  AcheArray* a = ache_map_keys(m);
  for (int64_t i = 0; i < a->len; i++)
    a->data[i] = ache_map_get(m, (const char*)(uintptr_t)a->data[i]);
  return a;
}
static __attribute__((unused)) const char* ache_chr(int64_t c) {
  if (c < 1 || c > 255) { fprintf(stderr, "chr out of range\n"); exit(1); }
  /* One-byte strings are interned: chr in a scan (the
     self-hosted lexer makes one per punctuation token)
     otherwise mallocs a fresh 2-byte string per call, and
     every one is retained for the life of the process. */
  static char tab[256][2];
  if (!tab[c][0]) { tab[c][0] = (char)c; ache_len_remember(tab[c], 1); }
  return tab[c];
}
/* Integer formatting by hand: snprintf("%lld") and
   printf("%lld\n") cost 100ns and 50ns a call in format parsing
   alone, and str() and print(int) are the two most common ways
   a program turns a number into text. Digits are generated
   least-significant first into a stack buffer; print writes
   the buffer and its newline in one fwrite. */
static int ache_fmt_int(int64_t v, char* buf) {
  static const char pairs[] =
    "0001020304050607080910111213141516171819"
    "2021222324252627282930313233343536373839"
    "4041424344454647484950515253545556575859"
    "6061626364656667686970717273747576777879"
    "8081828384858687888990919293949596979899";
  char tmp[20]; int n = 0;
  uint64_t u = v < 0 ? 0 - (uint64_t)v : (uint64_t)v;
  while (u >= 100) {
    uint64_t q = u / 100;
    unsigned r = (unsigned)(u - q * 100);
    tmp[n++] = pairs[r * 2 + 1];
    tmp[n++] = pairs[r * 2];
    u = q;
  }
  if (u >= 10) {
    tmp[n++] = pairs[u * 2 + 1];
    tmp[n++] = pairs[u * 2];
  } else {
    tmp[n++] = (char)('0' + u);
  }
  char* o = buf;
  if (v < 0) *o++ = '-';
  while (n) *o++ = tmp[--n];
  *o = 0;
  return (int)(o - buf);
}
static __attribute__((unused)) const char* ache_str(int64_t v) {
  char buf[24];
  int n = ache_fmt_int(v, buf);
  char* r = malloc((size_t)n + 1);
  memcpy(r, buf, (size_t)n + 1);
  ache_len_remember(r, n); return r;
}
static __attribute__((unused)) int ache_print_int(int64_t v) {
  char buf[24];
  int n = ache_fmt_int(v, buf);
  buf[n] = '\n';
  return (int)fwrite(buf, 1, (size_t)n + 1, stdout);
}
static __attribute__((unused)) int ache_eprint_int(int64_t v) {
  /* flush stdout first so print/eprint keep their order when
     both streams land in one file, as the fprintf form did */
  fflush(stdout);
  char buf[24];
  int n = ache_fmt_int(v, buf);
  buf[n] = '\n';
  return (int)fwrite(buf, 1, (size_t)n + 1, stderr);
}
/* parse_int_or(s, d) is parse_int with a fallback instead of a
   trap: the same strict grammar (surrounding whitespace and a
   sign, nothing else), and d for anything parse_int rejects,
   out-of-range included. One try-helper backs both, so the
   grammar cannot drift; *range tells the trap which of its
   two messages to print. */
static bool ache_try_parse_int(const char* s, int64_t* out, int* range) {
  const char* p = s;
  *range = 0;
  while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
  int neg = 0;
  if (*p == '+' || *p == '-') { neg = *p == '-'; p++; }
  if (*p < '0' || *p > '9') return false;
  uint64_t lim = neg ? 9223372036854775808ULL : 9223372036854775807ULL;
  uint64_t v = 0;
  while (*p >= '0' && *p <= '9') {
    uint64_t d = (uint64_t)(*p++ - '0');
    if (v > (lim - d) / 10) { *range = 1; return false; }
    v = v * 10 + d;
  }
  while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
  if (*p) return false;
  if (neg) *out = v == 9223372036854775808ULL ? INT64_MIN : -(int64_t)v;
  else *out = (int64_t)v;
  return true;
}
static __attribute__((unused)) int64_t ache_parse_int(const char* s) {
  int64_t v; int range;
  if (!ache_try_parse_int(s, &v, &range)) {
    fprintf(stderr, range ? "parse_int: integer out of range\n" : "parse_int: invalid integer\n");
    exit(1);
  }
  return v;
}
static __attribute__((unused)) int64_t ache_parse_int_or(const char* s, int64_t d) {
  int64_t v; int range;
  return ache_try_parse_int(s, &v, &range) ? v : d;
}
/* str_float is the shortest decimal that parses back to the
   same double. The old search formatted every precision from 1
   to 17 with snprintf and parsed each candidate (and both
   neighbours) back with strtod: up to fifty conversions, about
   5us a call, the most expensive builtin in a plain loop -- and
   print(float) pays it too. This formats once at 17 digits,
   derives every shorter candidate from those digits by integer
   rounding, and binary-searches the precision (a p-digit hit
   padded with a zero is a p+1 hit, so the predicate is
   monotone), probing the top two precisions first because most
   values need one of them. Candidates are spelled by hand and
   only parsed back, a handful of strtod calls in all.
   Two facts keep the output byte-identical to the old search.
   Rounding the 17 digits to p places gives the same nearest
   p-digit decimal as rounding x itself, except when the
   discarded tail is exactly 500..0 -- x may sit either side of
   that midpoint -- so that one case asks snprintf again. And a
   neighbour one last-digit step from the nearest can only
   round-trip at p == 16 for a normal x: at p <= 15 it sits at
   least half a spacing (5*10^(e-15)) from x, outside the
   round-trip interval (half an ulp, at most 1.11*10^(e-15));
   the asymmetric interval at a power of two is the p == 16
   case. Subnormals have a relatively larger ulp, so they keep
   neighbours and the snprintf tie-break at every precision. */
static int ache_str_float_try(double x, int neg, int sub,
                              uint64_t d17, int e17, int p,
                              char* dig, int* nd_out, int* e_out) {
  static const uint64_t pow10_[18] = {
    1ULL, 10ULL, 100ULL, 1000ULL, 10000ULL, 100000ULL, 1000000ULL,
    10000000ULL, 100000000ULL, 1000000000ULL, 10000000000ULL,
    100000000000ULL, 1000000000000ULL, 10000000000000ULL,
    100000000000000ULL, 1000000000000000ULL, 10000000000000000ULL,
    100000000000000000ULL};
  uint64_t scale = pow10_[17 - p];
  uint64_t tail = p == 17 ? 0 : d17 % scale;
  uint64_t c0;
  if ((p == 16 || sub) && tail == scale / 2) {
    char buf[64];
    snprintf(buf, sizeof buf, "%.*e", (p - 1) & 31, x);
    const char* t = buf;
    if (*t == '-') t++;
    uint64_t d = 0;
    for (; *t >= '0' && *t <= '9'; t++)
      d = d * 10 + (uint64_t)(*t - '0');
    if (*t == '.')
      for (t++; *t >= '0' && *t <= '9'; t++)
        d = d * 10 + (uint64_t)(*t - '0');
    /* a carry (9.99..e rounding to 1.00..e+1) shifts the digits
       one place against e17 */
    c0 = atoi(t + 1) == e17 ? d : d * 10;
  } else {
    c0 = (d17 + scale / 2) / scale;
  }
  int nk = p == 16 || sub ? 3 : 1;
  for (int k = 0; k < nk; k++) {
    int64_t cc = (int64_t)c0 + (k == 0 ? 0 : k == 1 ? -1 : 1);
    if (cc <= 0) continue;
    int exp10 = e17 - p + 1;
    char cand[64];
    char* o = cand;
    if (neg) *o++ = '-';
    char tmp[24]; int n = 0;
    uint64_t v = (uint64_t)cc;
    while (v) { tmp[n++] = (char)('0' + v % 10); v /= 10; }
    for (int i = 0; i < n; i++) *o++ = tmp[n - 1 - i];
    *o++ = 'e';
    if (exp10 < 0) { *o++ = '-'; exp10 = -exp10; }
    char etmp[8]; int en = 0;
    if (!exp10) etmp[en++] = '0';
    while (exp10) {
      etmp[en++] = (char)('0' + exp10 % 10); exp10 /= 10;
    }
    for (int i = 0; i < en; i++) *o++ = etmp[en - 1 - i];
    *o = 0;
    if (strtod(cand, 0) == x) {
      for (int i = 0; i < n; i++) dig[i] = tmp[n - 1 - i];
      dig[n] = 0;
      *nd_out = n;
      *e_out = e17 - p + 1 + n - 1;
      return 1;
    }
  }
  return 0;
}
static __attribute__((unused)) const char* ache_str_float(double x) {
  char* r = malloc(64);
  if (x != x) { strcpy(r, "nan"); return r; }
  if (x > 1.7976931348623157e308) { strcpy(r, "inf"); return r; }
  if (x < -1.7976931348623157e308) { strcpy(r, "-inf"); return r; }
  if (x == 0) { strcpy(r, 1.0 / x < 0 ? "-0.0" : "0.0"); return r; }
  char buf[64];
  snprintf(buf, sizeof buf, "%.16e", x);
  const char* t = buf;
  int neg = 0;
  if (*t == '-') { neg = 1; t++; }
  uint64_t d17 = 0;
  for (; *t >= '0' && *t <= '9'; t++)
    d17 = d17 * 10 + (uint64_t)(*t - '0');
  if (*t == '.')
    for (t++; *t >= '0' && *t <= '9'; t++)
      d17 = d17 * 10 + (uint64_t)(*t - '0');
  int e17 = atoi(t + 1);
  int sub = x < 2.2250738585072014e-308 &&
            x > -2.2250738585072014e-308;
  /* trailing zeros of the 17 digits strip for free: the shorter
     spelling is the same value, so it round-trips too */
  int hi = 17;
  uint64_t v = d17;
  while (hi > 1 && v % 10 == 0) { v /= 10; hi--; }
  char dig[24]; int nd = 0, e = 0, lo = 1;
  if (hi > 1 &&
      !ache_str_float_try(x, neg, sub, d17, e17, hi - 1, dig, &nd, &e)) {
    lo = hi;
  } else if (hi > 2 &&
             !ache_str_float_try(x, neg, sub, d17, e17, hi - 2,
                                 dig, &nd, &e)) {
    lo = hi - 1;
  } else {
    if (hi > 2) hi -= 2;
    while (lo < hi) {
      int mid = (lo + hi) / 2;
      if (ache_str_float_try(x, neg, sub, d17, e17, mid, dig, &nd, &e))
        hi = mid;
      else
        lo = mid + 1;
    }
  }
  if (!ache_str_float_try(x, neg, sub, d17, e17, lo, dig, &nd, &e))
    ache_str_float_try(x, neg, sub, d17, e17, 17, dig, &nd, &e);
  while (nd > 1 && dig[nd-1] == '0') nd--;
  dig[nd] = 0;
  char* o = r;
  if (neg) *o++ = '-';
  if (e >= -4 && e < 16) {
    if (e >= nd - 1) {
      memcpy(o, dig, nd); o += nd;
      for (int i = 0; i < e - (nd - 1); i++) *o++ = '0';
      *o++ = '.'; *o++ = '0';
    } else if (e >= 0) {
      memcpy(o, dig, e + 1); o += e + 1;
      *o++ = '.';
      memcpy(o, dig + e + 1, nd - e - 1); o += nd - e - 1;
    } else {
      *o++ = '0'; *o++ = '.';
      for (int i = 0; i < -e - 1; i++) *o++ = '0';
      memcpy(o, dig, nd); o += nd;
    }
  } else {
    *o++ = dig[0];
    if (nd > 1) { *o++ = '.'; memcpy(o, dig + 1, nd - 1); o += nd - 1; }
    o += sprintf(o, "e%+03d", e);
  }
  *o = 0;
  return r;
}
/* parse_float_or(s, d) is parse_float with a fallback instead
   of NaN -- which parse_float also returns for the valid
   spelling "nan", so a caller could not tell a failed parse
   from a parsed NaN. One try-helper backs both: a valid
   "nan"/"inf" still parses to nan/inf, only invalid input
   falls back. */
static bool ache_try_parse_float(const char* s, double* out) {
  const char* p = s;
  while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
  const char* q = p;
  while (*q) q++;
  while (q > p && (q[-1] == ' ' || q[-1] == '\t' || q[-1] == '\n' || q[-1] == '\r')) q--;
  uint64_t bits;
  if ((q - p == 3 && !strncmp(p, "inf", 3)) || (q - p == 4 && !strncmp(p, "+inf", 4))) { bits = 0x7ff0000000000000ULL; memcpy(out, &bits, 8); return true; }
  if (q - p == 4 && !strncmp(p, "-inf", 4)) { bits = 0xfff0000000000000ULL; memcpy(out, &bits, 8); return true; }
  if (q - p == 3 && !strncmp(p, "nan", 3)) { bits = 0x7ff8000000000000ULL; memcpy(out, &bits, 8); return true; }
  const char* t = p;
  if (t < q && (*t == '+' || *t == '-')) t++;
  int ndig = 0;
  while (t < q && *t >= '0' && *t <= '9') { t++; ndig++; }
  if (t < q && *t == '.') {
    t++;
    while (t < q && *t >= '0' && *t <= '9') { t++; ndig++; }
  }
  if (!ndig) return false;
  if (t < q && (*t == 'e' || *t == 'E')) {
    t++;
    if (t < q && (*t == '+' || *t == '-')) t++;
    int edig = 0;
    while (t < q && *t >= '0' && *t <= '9') { t++; edig++; }
    if (!edig) return false;
  }
  if (t != q) return false;
  *out = strtod(s, 0);
  return true;
}
static __attribute__((unused)) double ache_parse_float(const char* s) {
  double v;
  if (ache_try_parse_float(s, &v)) return v;
  uint64_t bits = 0x7ff8000000000000ULL;
  memcpy(&v, &bits, 8);
  return v;
}
static __attribute__((unused)) double ache_parse_float_or(const char* s, double d) {
  double v;
  return ache_try_parse_float(s, &v) ? v : d;
}
static __attribute__((unused)) bool ache_starts_with(const char* s, const char* p) { return !strncmp(s, p, (size_t)ache_str_len(p)); }
/* strip_prefix/strip_suffix remove one exact affix, the
   counterpart of starts_with/ends_with: a string without
   the affix (an affix longer than the string included)
   passes through unchanged, and an empty affix is the
   identity, mirroring starts_with(s, ""). Byte semantics,
   like slice. Removing the whole string gives "". */
static __attribute__((unused)) const char* ache_strip_prefix(const char* s, const char* p) {
  size_t n = (size_t)ache_str_len(s), m = (size_t)ache_str_len(p);
  if (m > n || memcmp(s, p, m)) return s;
  char* r = malloc(n - m + 1); memcpy(r, s + m, n - m); r[n - m] = 0; return r;
}
static __attribute__((unused)) const char* ache_strip_suffix(const char* s, const char* p) {
  size_t n = (size_t)ache_str_len(s), m = (size_t)ache_str_len(p);
  if (m > n || memcmp(s + n - m, p, m)) return s;
  char* r = malloc(n - m + 1); memcpy(r, s, n - m); r[n - m] = 0; return r;
}
static __attribute__((unused)) bool ache_contains(const char* s, const char* p) { return strstr(s, p) != 0; }
static __attribute__((unused)) int64_t ache_index_of(const char* s, const char* p) { const char* hit = strstr(s, p); return hit ? hit - s : -1; }
/* index_of_from(s, p, start): first hit at or after start,
   -1 when absent; an empty needle matches at start,
   mirroring index_of at 0. start must lie in 0..len(s),
   trapping like slice outside it. The barrier hides a
   constant start from the C compiler, like byte_at:
   index_of_from("hello", "l", 6) is a runtime trap,
   not a -Werror array-bounds rejection. */
static __attribute__((unused)) int64_t ache_index_of_from(const char* s, const char* p, int64_t start) {
  __asm__ volatile("" : "+r"(start));
  if (start < 0 || start > ache_str_len(s)) { fprintf(stderr, "index_of_from out of bounds\n"); exit(1); }
  const char* hit = strstr(s + start, p);
  return hit ? hit - s : -1;
}
/* last_index_of is Knuth-Morris-Pratt keeping the last hit:
   linear even on repetitive text, where rescanning from every
   start is quadratic. Between partial matches (j == 0) memchr
   skips to the next first byte, so ordinary text scans at
   memchr speed instead of byte by byte. An empty needle
   matches at the end, mirroring index_of at 0. */
static __attribute__((unused)) int64_t ache_last_index_of(const char* s, const char* p) {
  size_t n = (size_t)ache_str_len(s), m = strlen(p);
  if (!m) return (int64_t)n;
  if (m > n) return -1;
  size_t* pi = malloc(m * sizeof(size_t));
  if (!pi) {
    for (size_t i = n - m + 1; i-- > 0;) if (s[i] == p[0] && !memcmp(s + i, p, m)) return (int64_t)i;
    return -1;
  }
  pi[0] = 0;
  for (size_t i = 1; i < m; i++) {
    size_t j = pi[i - 1];
    while (j > 0 && p[i] != p[j]) j = pi[j - 1];
    if (p[i] == p[j]) j++;
    pi[i] = j;
  }
  int64_t last = -1;
  size_t j = 0;
  for (size_t i = 0; i < n; i++) {
    if (j == 0 && s[i] != p[0]) {
      const char* hit = memchr(s + i, p[0], n - i);
      if (!hit) break;
      i = (size_t)(hit - s);
    }
    while (j > 0 && s[i] != p[j]) j = pi[j - 1];
    if (s[i] == p[j]) j++;
    if (j == m) { last = (int64_t)(i + 1 - m); j = pi[j - 1]; }
  }
  free(pi);
  return last;
}
/* split_once/rsplit_once cut at the first/last separator only:
   two pieces when it occurs (the far piece keeps any further
   separators), one piece -- the whole string -- when it does
   not, so len == 2 is the found test and no piece is ever a
   sentinel. An empty separator matches at the start/end,
   mirroring index_of/last_index_of, whose search both reuse. */
static AcheArray* ache_split_once_at(const char* s, const char* sep, int64_t at) {
  AcheArray* a = malloc(sizeof(AcheArray)); a->len = 0; a->cap = 8; a->data = malloc(sizeof(int64_t) * a->cap);
  if (at < 0) {
    a->data[a->len++] = (int64_t)(uintptr_t)s;
    return a;
  }
  char* head = malloc(at + 1); memcpy(head, s, at); head[at] = 0;
  a->data[a->len++] = (int64_t)(uintptr_t)head;
  a->data[a->len++] = (int64_t)(uintptr_t)(s + at + (int64_t)strlen(sep));
  return a;
}
static __attribute__((unused)) AcheArray* ache_split_once(const char* s, const char* sep) {
  return ache_split_once_at(s, sep, ache_index_of(s, sep));
}
static __attribute__((unused)) AcheArray* ache_rsplit_once(const char* s, const char* sep) {
  return ache_split_once_at(s, sep, ache_last_index_of(s, sep));
}
static __attribute__((unused)) int64_t ache_count(const char* s, const char* p) {
  size_t m = strlen(p);
  if (!m) return (int64_t)strlen(s) + 1;
  int64_t count = 0;
  for (const char* q = s; (q = strstr(q, p)) != 0; q += m) count++;
  return count;
}
static __attribute__((unused)) bool ache_ends_with(const char* s, const char* p) {
  size_t n = (size_t)ache_str_len(s), m = (size_t)ache_str_len(p);
  return m <= n && !memcmp(s + n - m, p, m);
}
static __attribute__((unused)) const char* ache_replace(const char* s, const char* from, const char* to) {
  size_t fl = strlen(from);
  if (!fl) return s;
  size_t tl = strlen(to), sl = strlen(s);
  if (!strcmp(from, to)) return s;
  if (!strstr(s, from)) return s;
  /* A potentially huge growing result keeps the old count-first
     exact allocation: growing into it by doubling would touch
     (and copy) gigabytes before the allocation that the exact
     size fails cleanly on, turning out-of-memory into an OOM
     kill. The bound is the all-matches worst case, so a sparse
     needle in a very long text also takes this path. */
  if (tl > fl && (sl / fl > (SIZE_MAX - sl) / (tl - fl) ||
                  sl + (sl / fl) * (tl - fl) > 536870912)) {
    size_t count = 0;
    for (const char* p = s; (p = strstr(p, from)) != 0; p += fl) count++;
    if (count > (SIZE_MAX - sl - 1) / (tl - fl)) { fprintf(stderr, "replace: result too large\n"); exit(1); }
    char* r = malloc(sl - count * fl + count * tl + 1);
    char* o = r; const char* p = s; const char* hit;
    while ((hit = strstr(p, from)) != 0) {
      memcpy(o, p, hit - p); o += hit - p;
      memcpy(o, to, tl); o += tl;
      p = hit + fl;
    }
    strcpy(o, p);
    ache_len_remember(r, (int64_t)strlen(r)); return r;
  }
  /* One strstr pass into a growing buffer, instead of counting
     matches with a first pass and rescanning with a second: the
     search is the expensive part on long text. The buffer starts
     at the input size (a shrinking replacement never grows it)
     and doubles; a result that would overflow SIZE_MAX traps
     with the same message the count check used. Strings are
     never freed, so an over-grown buffer is shrunk back when it
     ended up more than twice the result. */
  size_t cap = sl + 1, len = 0;
  char* r = malloc(cap);
  const char* p = s; const char* hit;
  while ((hit = strstr(p, from)) != 0) {
    size_t seg = (size_t)(hit - p);
    if (seg > SIZE_MAX - 1 - len || tl > SIZE_MAX - 1 - len - seg) { fprintf(stderr, "replace: result too large\n"); exit(1); }
    size_t need = len + seg + tl + 1;
    if (need > cap) {
      while (cap < need) { if (cap > SIZE_MAX / 2) { cap = need; break; } cap *= 2; }
      r = realloc(r, cap);
    }
    memcpy(r + len, p, seg); len += seg;
    memcpy(r + len, to, tl); len += tl;
    p = hit + fl;
  }
  size_t tail = strlen(p);
  if (tail > SIZE_MAX - 1 - len) { fprintf(stderr, "replace: result too large\n"); exit(1); }
  if (len + tail + 1 > cap) { cap = len + tail + 1; r = realloc(r, cap); }
  memcpy(r + len, p, tail + 1);
  if (cap > 2 * (len + tail + 1)) { char* nb = ache_try_realloc(r, len + tail + 1); if (nb) r = nb; }
  ache_len_remember(r, (int64_t)(len + tail)); return r;
}
/* Filling a buffer with a cycling pattern (repeat, pad) by
   doubling memcpy: each step copies everything written so
   far, so a 100KB fill is ~17 memcpys instead of one memcpy
   per copy (repeat) or a modulo per byte (pad). A one-byte
   pattern is memset, a pattern of eight bytes or more copies
   directly (doubling would copy the result twice for no
   call saving worth having), and a short fill cycles by index, which
   beats both the modulo and the call setup. Plain inline,
   not always_inline: forcing it makes gcc's fortified memcpy
   claim a zero-size destination on constant-folded pad calls. */
static inline void ache_fill_cycle(char* r, const char* s, size_t sl, size_t total) {
  if (sl == 1) { memset(r, (unsigned char)s[0], total); return; }
  if (total <= 32) {
    size_t j = 0;
    for (size_t i = 0; i < total; i++) { r[i] = s[j]; if (++j == sl) j = 0; }
    return;
  }
  if (sl >= 8) {
    size_t full = total - total % sl, done = 0;
    while (done < full) { memcpy(r + done, s, sl); done += sl; }
    if (done < total) memcpy(r + done, s, total - done);
    return;
  }
  size_t done = sl < total ? sl : total;
  memcpy(r, s, done);
  while (done < total) {
    size_t chunk = done < total - done ? done : total - done;
    memcpy(r + done, r, chunk);
    done += chunk;
  }
}
static __attribute__((unused)) const char* ache_repeat(const char* s, int64_t n) {
  size_t sl = strlen(s);
  if (n <= 0 || !sl) return "";
  if (n == 1) return s;
  if ((uint64_t)n > (SIZE_MAX / 2 - 1) / sl) { fprintf(stderr, "repeat: result too large\n"); exit(1); }
  size_t total = sl * (size_t)n;
  char* r = malloc(total + 1);
  if (!r) { fprintf(stderr, "repeat: result too large\n"); exit(1); }
  if (sl >= 8) { for (int64_t i = 0; i < n; i++) memcpy(r + sl * (size_t)i, s, sl); }
  else ache_fill_cycle(r, s, sl, total);
  r[total] = 0;
  ache_len_remember(r, (int64_t)total); return r;
}
/* trim, trim_start and trim_end share one whitespace set
   (space, tab, LF, CR -- the is_space set); trim_start and
   trim_end leave the other end untouched. */
static const char* ache_trim_side(const char* s, int start, int end) {
  const char* orig = s;
  if (start) while (*s == ' ' || *s == '\t' || *s == '\n' || *s == '\r') s++;
  size_t full = strlen(s), n = full;
  if (end) while (n && (s[n-1] == ' ' || s[n-1] == '\t' || s[n-1] == '\n' || s[n-1] == '\r')) n--;
  if (s == orig && n == full) return s;
  if (n == full) return s;
  char* r = malloc(n + 1); memcpy(r, s, n); r[n] = 0;
  ache_len_remember(r, (int64_t)n); return r;
}
static __attribute__((unused)) const char* ache_trim(const char* s) { return ache_trim_side(s, 1, 1); }
static __attribute__((unused)) const char* ache_trim_start(const char* s) { return ache_trim_side(s, 1, 0); }
static __attribute__((unused)) const char* ache_trim_end(const char* s) { return ache_trim_side(s, 0, 1); }
/* trim_chars trims bytes in the cutset from both ends; an
   empty cutset is the identity. Byte semantics, like trim.
   The cutset goes in a 256-entry table first, so the scan is
   linear in the string plus the cutset, never their product. */
static __attribute__((unused)) const char* ache_trim_chars(const char* s, const char* cut) {
  bool in_cut[256] = {0};
  for (const unsigned char* c = (const unsigned char*)cut; *c; c++) in_cut[*c] = true;
  while (*s && in_cut[(unsigned char)*s]) s++;
  size_t full = strlen(s), n = full;
  while (n && in_cut[(unsigned char)s[n-1]]) n--;
  if (n == full) return s;
  char* r = malloc(n + 1); memcpy(r, s, n); r[n] = 0;
  ache_len_remember(r, (int64_t)n); return r;
}
/* pad_left/pad_right pad to a byte width, cycling the pad
   string and truncating it; already-wide strings pass through.
   An empty pad traps only when padding is actually needed. */
static __attribute__((unused)) const char* ache_pad(const char* s, int64_t w, const char* pad, int left, const char* who) {
  size_t sl = strlen(s);
  if (w <= (int64_t)sl) return s;
  size_t pl = strlen(pad);
  if (!pl) { fprintf(stderr, "%s: empty pad\n", who); exit(1); }
  if ((uint64_t)w > SIZE_MAX / 4) { fprintf(stderr, "%s: result too large\n", who); exit(1); }
  size_t need = (size_t)w - sl;
  char* r = malloc(need + sl + 1);
  if (!r) { fprintf(stderr, "%s: result too large\n", who); exit(1); }
  if (left) { ache_fill_cycle(r, pad, pl, need); memcpy(r + need, s, sl); }
  else { memcpy(r, s, sl); ache_fill_cycle(r + sl, pad, pl, need); }
  r[need + sl] = 0;
  ache_len_remember(r, (int64_t)(need + sl)); return r;
}
static __attribute__((unused)) const char* ache_pad_left(const char* s, int64_t w, const char* pad) { return ache_pad(s, w, pad, 1, "pad_left"); }
static __attribute__((unused)) const char* ache_pad_right(const char* s, int64_t w, const char* pad) { return ache_pad(s, w, pad, 0, "pad_right"); }
/* upper/lower fold ASCII letters only; every other byte,
   including UTF-8 sequences, passes through unchanged. */
static __attribute__((unused)) const char* ache_case(const char* s, int up) {
  size_t n = strlen(s), i = 0;
  if (up) { while (i < n && !(s[i] >= 'a' && s[i] <= 'z')) i++; }
  else { while (i < n && !(s[i] >= 'A' && s[i] <= 'Z')) i++; }
  if (i == n) return s;
  char* r = malloc(n + 1);
  memcpy(r, s, i);
  for (; i < n; i++) {
    char c = s[i];
    if (up && c >= 'a' && c <= 'z') c -= 'a' - 'A';
    if (!up && c >= 'A' && c <= 'Z') c += 'a' - 'A';
    r[i] = c;
  }
  r[n] = 0;
  ache_len_remember(r, (int64_t)n); return r;
}
static __attribute__((unused)) bool ache_is_digit(int64_t c) { return c >= 48 && c <= 57; }
static __attribute__((unused)) bool ache_is_alpha(int64_t c) { return (c >= 65 && c <= 90) || (c >= 97 && c <= 122); }
static __attribute__((unused)) bool ache_is_space(int64_t c) { return c == 32 || c == 9 || c == 10 || c == 13; }
static __attribute__((unused)) bool ache_is_upper(int64_t c) { return c >= 65 && c <= 90; }
static __attribute__((unused)) bool ache_is_lower(int64_t c) { return c >= 97 && c <= 122; }
static __attribute__((unused)) bool ache_is_hex_digit(int64_t c) { return (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102); }
static __attribute__((unused)) bool ache_is_alnum(int64_t c) { return ache_is_digit(c) || ache_is_alpha(c); }
static __attribute__((unused)) bool ache_is_nan(double x) { return x != x; }
static __attribute__((unused)) bool ache_is_inf(double x) { return x != 0 && x * 2 == x; }
static __attribute__((unused)) bool ache_is_finite(double x) { return x - x == 0; }
static __attribute__((unused)) double ache_floor(double x) { if (!(x == x) || x == 0 || x >= 4503599627370496.0 || x <= -4503599627370496.0) return x; double r = (double)(int64_t)x; return r > x ? r - 1 : r; }
static __attribute__((unused)) double ache_ceil(double x) { if (!(x == x) || x == 0 || x >= 4503599627370496.0 || x <= -4503599627370496.0) return x; double r = (double)(int64_t)x; if (r < x) return r + 1; return r == 0 && x < 0 ? -0.0 : r; }
/* to_int truncates toward zero, like integer division. nan,
   inf and values outside int64 trap instead of invoking C's
   undefined conversion, mirroring parse_int's range trap:
   -2^63 is representable and converts to INT64_MIN, and the
   first double past the top of the range is 2^63. to_float
   rounds to nearest, so integers past 2^53 may not
   round-trip. */
static __attribute__((unused)) int64_t ache_to_int(double x) {
  if (!(x >= -9223372036854775808.0 && x < 9223372036854775808.0)) { fprintf(stderr, "to_int out of range\n"); exit(1); }
  return (int64_t)x;
}
static __attribute__((unused)) double ache_to_float(int64_t v) { return (double)v; }
/* trunc drops the fraction toward zero; round is half away from
   zero, like C round. Both build on floor/ceil so no libm is
   needed, signed zero survives (trunc(-0.5) and round(-0.4) are
   -0), and values at and past 2^52 are already integral. */
static __attribute__((unused)) double ache_trunc(double x) { return x < 0 ? ache_ceil(x) : ache_floor(x); }
static __attribute__((unused)) double ache_round(double x) {
  if (!(x == x) || x == 0 || x >= 4503599627370496.0 || x <= -4503599627370496.0) return x;
  double f = ache_floor(x);
  double d = x - f;
  double r = d < 0.5 ? f : d > 0.5 ? f + 1 : (x < 0 ? f : f + 1);
  return r == 0 && x < 0 ? -0.0 : r;
}
/* Correctly rounded sqrt without libm. nan (payload kept), inf
   and both zeros pass through; a negative input is nan. For a
   normal positive input the root is approximated by Newton
   iteration on the reciprocal root (a bit hack seeds it, four
   rounds land within a few ulp) and then corrected exactly:
   the approximation's mantissa, rescaled to the integer root
   of the scaled mantissa, is stepped by whole ulps until its
   square brackets the target, and rounded to nearest (a tie
   cannot occur). The correction makes the result exact
   however good the approximation is; it only has to be close,
   which the guard below checks, falling back to the
   digit-by-digit integer root otherwise. Subnormals take the
   integer path too. The old path ran 53 __int128 steps for
   every call, ~500ns; this is a handful of double multiplies. */
static __attribute__((unused)) double ache_sqrt(double x) {
  if (x != x || x == 0) return x;
  if (x < 0) return 0.0 / 0.0;
  uint64_t u; memcpy(&u, &x, 8);
  int e = (int)(u >> 52) & 0x7ff;
  uint64_t m = u & 0xfffffffffffffULL;
  if (e == 0x7ff) return x;
  int sub = e == 0;
  if (sub) {
    x *= 4503599627370496.0; memcpy(&u, &x, 8);
    e = (int)(u >> 52) & 0x7ff; m = u & 0xfffffffffffffULL; e -= 52;
  }
  m |= 0x10000000000000ULL;
  e -= 1023;
  if (e & 1) { m <<= 1; e -= 1; }
  unsigned __int128 n = (unsigned __int128)m << 52;
  unsigned __int128 s = 0;
  int approx = 0;
  if (!sub) {
    uint64_t seed; memcpy(&seed, &x, 8);
    seed = 0x5fe6eb50c7b537a9ULL - (seed >> 1);
    double y; memcpy(&y, &seed, 8);
    for (int i = 0; i < 4; i++) y = y * (1.5 - 0.5 * (x * y) * y);
    double r = x * y;
    uint64_t ru; memcpy(&ru, &r, 8);
    int sh = (int)(ru >> 52) - 1023 - e / 2;
    if (sh >= -2 && sh <= 2) {
      uint64_t rm = (ru & 0xfffffffffffffULL) | 0x10000000000000ULL;
      s = sh >= 0 ? (unsigned __int128)(rm << sh)
                  : (unsigned __int128)(rm >> -sh);
      /* The approximation must land near the root; if it ever
         did not, stepping ulp by ulp would crawl, so only
         trust it inside a generous bracket. */
      unsigned __int128 lo = s > 4096 ? s - 4096 : 0;
      if (lo * lo <= n && (s + 4096) * (s + 4096) >= n) approx = 1;
    }
  }
  if (approx) {
    while ((s + 1) * (s + 1) <= n) s++;
    while (s * s > n) s--;
    n -= s * s;
  } else {
    unsigned __int128 bit = (unsigned __int128)1 << 104;
    while (bit) {
      if (n >= s + bit) { n -= s + bit; s = (s >> 1) + bit; }
      else s >>= 1;
      bit >>= 2;
    }
  }
  if (n > s) s += 1;
  e = e / 2 + 1023;
  if (s >> 53) { s >>= 1; e += 1; }
  u = ((uint64_t)e << 52) | ((uint64_t)s & 0xfffffffffffffULL);
  double r; memcpy(&r, &u, 8); return r;
}
static __attribute__((unused)) const char* ache_upper(const char* s) { return ache_case(s, 1); }
static __attribute__((unused)) const char* ache_lower(const char* s) { return ache_case(s, 0); }
/* capitalize folds only the first byte (ASCII a-z to A-Z) and
   leaves the rest untouched, unlike Python; empty stays empty. */
static __attribute__((unused)) const char* ache_capitalize(const char* s) {
  if (!(s[0] >= 'a' && s[0] <= 'z')) return s;
  size_t n = strlen(s);
  char* r = malloc(n + 1); memcpy(r, s, n + 1);
  r[0] -= 'a' - 'A';
  ache_len_remember(r, (int64_t)n); return r;
}
/* Path helpers are pure string operations on '/' only: no "." or
   ".." normalization, and path_join is not a sandbox -- an absolute
   second argument replaces the first, like Python. path_dir of a
   bare name is "", of "/x" is "/"; path_base of "/" or "" is "". */
static __attribute__((unused)) const char* ache_path_dup(const char* s, size_t n) {
  char* r = malloc(n + 1); memcpy(r, s, n); r[n] = 0; return r;
}
static __attribute__((unused)) const char* ache_path_join(const char* a, const char* b) {
  if (b[0] == '/') return b;
  size_t an = strlen(a);
  while (an > 1 && a[an-1] == '/') an--;
  if (!an) return b;
  if (!b[0]) return ache_path_dup(a, an);
  size_t bn = strlen(b);
  int slash = a[an-1] != '/';
  size_t need = an + (size_t)slash;
  if (need < an || bn >= SIZE_MAX - need) { fprintf(stderr, "path_join: result too large\n"); exit(1); }
  char* r = malloc(need + bn + 1);
  memcpy(r, a, an);
  if (slash) r[an] = '/';
  memcpy(r + need, b, bn + 1);
  return r;
}
static __attribute__((unused)) const char* ache_path_dir(const char* p) {
  size_t n = strlen(p);
  while (n && p[n-1] == '/') n--;
  if (!n) return p[0] == '/' ? "/" : "";
  size_t i = n;
  while (i && p[i-1] != '/') i--;
  if (!i) return "";
  size_t d = i - 1;
  while (d > 1 && p[d-1] == '/') d--;
  if (!d) return "/";
  return ache_path_dup(p, d);
}
static __attribute__((unused)) const char* ache_path_base(const char* p) {
  size_t n = strlen(p);
  while (n && p[n-1] == '/') n--;
  if (!n) return "";
  size_t i = n;
  while (i && p[i-1] != '/') i--;
  return ache_path_dup(p + i, n - i);
}
/* path_ext keeps the dot (".gz"); leading dots of the base name
   are not an extension, so ".gitignore" and ".." have none, and a
   dot in a directory part does not count. path_stem is the base
   name with that extension removed. */
static void ache_path_parts(const char* p, size_t* base, size_t* end, const char** dot) {
  size_t n = strlen(p);
  while (n && p[n-1] == '/') n--;
  size_t i = n;
  while (i && p[i-1] != '/') i--;
  size_t j = i;
  while (j < n && p[j] == '.') j++;
  size_t k = n;
  while (k > j && p[k-1] != '.') k--;
  *base = i; *end = n; *dot = k > j ? p + k - 1 : 0;
}
static __attribute__((unused)) const char* ache_path_ext(const char* p) {
  size_t base, end; const char* dot;
  ache_path_parts(p, &base, &end, &dot);
  (void)base;
  if (!dot) return "";
  return ache_path_dup(dot, end - (size_t)(dot - p));
}
static __attribute__((unused)) const char* ache_path_stem(const char* p) {
  size_t base, end; const char* dot;
  ache_path_parts(p, &base, &end, &dot);
  size_t stop = dot ? (size_t)(dot - p) : end;
  return ache_path_dup(p + base, stop - base);
}
static __attribute__((unused)) AcheArray* ache_arr_of(int n, ...) {
  AcheArray* a = malloc(sizeof(AcheArray));
  a->cap = n > 4 ? n : 4; a->len = n;
  a->data = malloc(sizeof(int64_t) * a->cap);
  va_list ap; va_start(ap, n);
  for (int i = 0; i < n; i++) a->data[i] = va_arg(ap, int64_t);
  va_end(ap); return a;
}
/* for-in iterates a snapshot: the elements are copied at loop
   entry, so pushing, clearing or writing the source array in
   the body cannot change what the loop still visits. Shallow:
   string elements share their text, as everywhere else. */
static __attribute__((unused)) AcheArray* ache_arr_snapshot(AcheArray* a) {
  if (a->len < 0 || (uint64_t)a->len > SIZE_MAX / sizeof(int64_t)) { fprintf(stderr, "array snapshot: result too large\n"); exit(1); }
  AcheArray* r = malloc(sizeof(AcheArray));
  r->len = a->len; r->cap = a->len > 4 ? a->len : 4;
  r->data = malloc(sizeof(int64_t) * (size_t)r->cap);
  if (a->len) memcpy(r->data, a->data, sizeof(int64_t) * (size_t)a->len);
  return r;
}
static __attribute__((unused)) int64_t ache_arr_get(AcheArray* a, int64_t i) {
  if (i < 0 || i >= a->len) { fprintf(stderr, "index out of bounds: %lld (len %lld)\n", (long long)i, (long long)a->len); exit(1); }
  return a->data[i];
}
static __attribute__((unused)) void ache_arr_push(AcheArray* a, int64_t v) {
  if (a->len == a->cap) { a->cap *= 2; a->data = realloc(a->data, sizeof(int64_t) * a->cap); }
  a->data[a->len++] = v;
}
/* pop removes and returns the last element; an empty
   array traps, like an out-of-bounds index. */
static __attribute__((unused)) int64_t ache_arr_pop(AcheArray* a) {
  if (a->len == 0) { fprintf(stderr, "pop from empty array\n"); exit(1); }
  return a->data[--a->len];
}
/* remove_at removes and returns element i, shifting the
   tail left; out of bounds traps like an index. */
static __attribute__((unused)) int64_t ache_arr_remove_at(AcheArray* a, int64_t i) {
  if (i < 0 || i >= a->len) { fprintf(stderr, "index out of bounds: %lld (len %lld)\n", (long long)i, (long long)a->len); exit(1); }
  int64_t v = a->data[i];
  memmove(a->data + i, a->data + i + 1, sizeof(int64_t) * (size_t)(a->len - i - 1));
  a->len--; return v;
}
/* insert puts v at index i (0..len), shifting the tail
   right; i == len appends, anything past it traps. The
   upper bounds test is unsigned, so a
   huge constant index stays -Werror clean in the C. */
static __attribute__((unused)) void ache_arr_insert(AcheArray* a, int64_t i, int64_t v) {
  if (i < 0 || (uint64_t)i > (uint64_t)a->len) { fprintf(stderr, "index out of bounds: %lld (len %lld)\n", (long long)i, (long long)a->len); exit(1); }
  if (a->len == a->cap) { a->cap = a->cap ? a->cap * 2 : 4; a->data = realloc(a->data, sizeof(int64_t) * a->cap); }
  memmove(a->data + i + 1, a->data + i, sizeof(int64_t) * (size_t)(a->len - i));
  a->data[i] = v; a->len++;
}
/* clear empties the array but keeps its capacity, so a
   reused buffer does not grow again from scratch. */
static __attribute__((unused)) void ache_arr_clear(AcheArray* a) { a->len = 0; }
/* truncate drops the tail past n, keeping capacity; n
   outside 0..len traps, like every other bound here. */
static __attribute__((unused)) void ache_arr_truncate(AcheArray* a, int64_t n) {
  if (n < 0 || n > a->len) { fprintf(stderr, "truncate out of bounds: %lld (len %lld)\n", (long long)n, (long long)a->len); exit(1); }
  a->len = n;
}
/* swap exchanges two elements; either index outside
   0..len traps, i == j is a no-op. */
static __attribute__((unused)) void ache_arr_swap(AcheArray* a, int64_t i, int64_t j) {
  if (i < 0 || i >= a->len) { fprintf(stderr, "index out of bounds: %lld (len %lld)\n", (long long)i, (long long)a->len); exit(1); }
  if (j < 0 || j >= a->len) { fprintf(stderr, "index out of bounds: %lld (len %lld)\n", (long long)j, (long long)a->len); exit(1); }
  int64_t v = a->data[i]; a->data[i] = a->data[j]; a->data[j] = v;
}
/* Array search shares the string search names: contains,
   index_of and last_index_of answer -1/absent the same way, and
   count counts equal elements. String elements compare by
   content, not by pointer. */
static bool ache_arr_eq(int64_t a, int64_t b, int is_str) {
  return is_str ? !strcmp((const char*)(uintptr_t)a, (const char*)(uintptr_t)b) : a == b;
}
static __attribute__((unused)) bool ache_arr_contains(AcheArray* a, int64_t v, int is_str) {
  for (int64_t i = 0; i < a->len; i++) if (ache_arr_eq(a->data[i], v, is_str)) return true;
  return false;
}
static __attribute__((unused)) int64_t ache_arr_index_of(AcheArray* a, int64_t v, int is_str) {
  for (int64_t i = 0; i < a->len; i++) if (ache_arr_eq(a->data[i], v, is_str)) return i;
  return -1;
}
static __attribute__((unused)) int64_t ache_arr_last_index_of(AcheArray* a, int64_t v, int is_str) {
  for (int64_t i = a->len - 1; i >= 0; i--) if (ache_arr_eq(a->data[i], v, is_str)) return i;
  return -1;
}
static __attribute__((unused)) int64_t ache_arr_count(AcheArray* a, int64_t v, int is_str) {
  int64_t n = 0;
  for (int64_t i = 0; i < a->len; i++) if (ache_arr_eq(a->data[i], v, is_str)) n++;
  return n;
}
static __attribute__((unused)) int64_t ache_arr_len(AcheArray* a) { return a->len; }
static __attribute__((unused)) void ache_arr_set(AcheArray* a, int64_t i, int64_t v) {
  if (i < 0 || i >= a->len) { fprintf(stderr, "index out of bounds: %lld (len %lld)\n", (long long)i, (long long)a->len); exit(1); }
  a->data[i] = v;
}
static __attribute__((unused)) int ache_cmp_int64(const void* pa, const void* pb) {
  int64_t a = *(const int64_t*)pa, b = *(const int64_t*)pb;
  return (a > b) - (a < b);
}
/* sort is LSD radix for large arrays: six 11-bit counting
   passes over the sign-flipped key, so the order is the
   signed order and the cost is linear with a small constant
   -- no comparator call per comparison, which is where
   qsort spends its time on plain int64 keys. Small arrays
   keep qsort: the auxiliary buffer (one extra array plus
   the counters, freed before returning) is not worth
   allocating for them. Six passes is even, so the result
   lands back in a->data with no copy-back pass. Equal keys
   are indistinguishable ints, so stability is unobservable
   either way. The buffer is an optimization, not a
   requirement: if it cannot be allocated, sort falls back
   to qsort instead of dying on an optional allocation. */
static __attribute__((unused)) void ache_sort(AcheArray* a) {
  int64_t n = a->len;
  if (n < 512) {
    if (n > 1) qsort(a->data, (size_t)n, sizeof(int64_t), ache_cmp_int64);
    return;
  }
  if ((uint64_t)n > (SIZE_MAX - 2048 * sizeof(size_t)) / sizeof(int64_t)) {
    qsort(a->data, (size_t)n, sizeof(int64_t), ache_cmp_int64);
    return;
  }
  char* buf = ache_try_malloc(sizeof(int64_t) * (size_t)n + 2048 * sizeof(size_t));
  if (!buf) {
    qsort(a->data, (size_t)n, sizeof(int64_t), ache_cmp_int64);
    return;
  }
  int64_t* aux = (int64_t*)buf;
  size_t* cnt = (size_t*)(buf + sizeof(int64_t) * (size_t)n);
  int64_t* src = a->data;
  int64_t* dst = aux;
  for (int shift = 0; shift < 64; shift += 11) {
    memset(cnt, 0, 2048 * sizeof(size_t));
    for (int64_t i = 0; i < n; i++)
      cnt[(((uint64_t)src[i] ^ 0x8000000000000000ULL) >> shift) & 2047]++;
    size_t sum = 0;
    for (int d = 0; d < 2048; d++) { size_t c = cnt[d]; cnt[d] = sum; sum += c; }
    for (int64_t i = 0; i < n; i++) {
      uint64_t key = (uint64_t)src[i] ^ 0x8000000000000000ULL;
      dst[cnt[(key >> shift) & 2047]++] = src[i];
    }
    int64_t* tmp = src; src = dst; dst = tmp;
  }
  free(buf);
}
static __attribute__((unused)) void ache_sort_strings(AcheArray* a) {
  ache_sort_str_array(a);
}
static __attribute__((unused)) void ache_reverse(AcheArray* a) {
  for (int64_t i = 0, j = a->len - 1; i < j; i++, j--) {
    int64_t t = a->data[i]; a->data[i] = a->data[j]; a->data[j] = t;
  }
}
/* list_dir returns entry names sorted bytewise, dotfiles included,
   "." and ".." excluded; a missing or unreadable directory traps,
   like read_file, instead of looking like an empty one. */
static __attribute__((unused)) AcheArray* ache_list_dir(const char* path) {
  DIR* d = opendir(path);
  if (!d) { fprintf(stderr, "cannot open directory "); ache_fprint_escaped(stderr, path); fprintf(stderr, "\n"); exit(2); }
  AcheArray* a = malloc(sizeof(AcheArray)); a->len = 0; a->cap = 8; a->data = malloc(sizeof(int64_t) * a->cap);
  struct dirent* e;
  errno = 0;
  while ((e = readdir(d)) != NULL) {
    if (strcmp(e->d_name, ".") && strcmp(e->d_name, "..")) {
      size_t n = strlen(e->d_name);
      char* name = malloc(n + 1); memcpy(name, e->d_name, n + 1);
      if (a->len == a->cap) { a->cap *= 2; a->data = realloc(a->data, sizeof(int64_t) * a->cap); }
      a->data[a->len++] = (int64_t)(uintptr_t)name;
    }
    errno = 0;
  }
  if (errno != 0) { fprintf(stderr, "cannot read directory "); ache_fprint_escaped(stderr, path); fprintf(stderr, "\n"); closedir(d); exit(2); }
  closedir(d);
  ache_sort_str_array(a);
  return a;
}
/* read_bytes is the input counterpart of write_bytes: the whole
   file as byte values 0..255, NUL included, where read_file
   refuses a NUL because a string cannot hold one. The failure
   contract is read_file's: a path that cannot be opened or read
   (a directory included) is a message and exit 2, never an empty
   array a program could mistake for an empty file. /dev/stdin
   reads the standard stream itself, like read_file. */
static __attribute__((unused)) AcheArray* ache_read_bytes(const char* path) {
  FILE* f = ache_open_read(path);
  if (!f) { fprintf(stderr, "cannot open %s\n", path); exit(2); }
  AcheArray* a = malloc(sizeof(AcheArray));
  a->len = 0; a->cap = 64; a->data = malloc(sizeof(int64_t) * a->cap);
  unsigned char buf[4096];
  for (;;) {
    size_t r = fread(buf, 1, sizeof(buf), f);
    if (a->len + (int64_t)r > a->cap) {
      while (a->len + (int64_t)r > a->cap) a->cap *= 2;
      a->data = realloc(a->data, sizeof(int64_t) * (size_t)a->cap);
    }
    for (size_t i = 0; i < r; i++) a->data[a->len++] = buf[i];
    if (r < sizeof(buf)) {
      if (ferror(f)) { fprintf(stderr, "cannot read %s\n", path); ache_close_stream(f); exit(2); }
      break;
    }
  }
  ache_close_stream(f);
  return a;
}
static __attribute__((unused)) bool ache_write_bytes(const char* path, AcheArray* bytes) {
  for (int64_t i = 0; i < bytes->len; i++)
    if (bytes->data[i] < 0 || bytes->data[i] > 255) { fprintf(stderr, "write_bytes: byte out of range\n"); exit(1); }
  FILE* f = ache_open_write(path, "wb");
  if (!f) return false;
  unsigned char buf[8192]; size_t n = 0; int ok = 1;
  for (int64_t i = 0; i < bytes->len; i++) {
    buf[n++] = (unsigned char)bytes->data[i];
    if (n == sizeof(buf)) { if (fwrite(buf, 1, n, f) != n) { ok = 0; break; } n = 0; }
  }
  if (ok && n && fwrite(buf, 1, n, f) != n) ok = 0;
  return ache_close_stream(f) == 0 && ok;
}
/* to_bytes/from_bytes convert between a string and its byte array,
   the in-memory counterpart of write_bytes: to_bytes is O(n) where
   byte_at in a loop re-measures the string. A string cannot hold
   NUL, so from_bytes traps on 0 like chr, and on values outside
   1..255 generally; write_bytes is the way to emit a 0 byte. */
static __attribute__((unused)) AcheArray* ache_to_bytes(const char* s) {
  size_t n = strlen(s);
  AcheArray* a = malloc(sizeof(AcheArray));
  a->cap = n > 4 ? (int64_t)n : 4; a->len = (int64_t)n;
  a->data = malloc(sizeof(int64_t) * (size_t)a->cap);
  for (size_t i = 0; i < n; i++) a->data[i] = (unsigned char)s[i];
  return a;
}
static __attribute__((unused)) const char* ache_from_bytes(AcheArray* bytes) {
  for (int64_t i = 0; i < bytes->len; i++)
    if (bytes->data[i] < 1 || bytes->data[i] > 255) { fprintf(stderr, "from_bytes: byte out of range\n"); exit(1); }
  char* r = malloc((size_t)bytes->len + 1);
  for (int64_t i = 0; i < bytes->len; i++) r[i] = (char)bytes->data[i];
  r[bytes->len] = 0;
  return r;
}
/* file_exists is true for any filesystem entry (a directory too),
   is_dir only for directories, is_file only for regular files
   (a fifo or device is neither); all follow symlinks, so a broken
   symlink is none of them. A missing path is false, never a
   trap: these are the probe a program makes before read_file
   or list_dir. */
static __attribute__((unused)) bool ache_file_exists(const char* path) {
  struct stat st;
  return stat(path, &st) == 0;
}
static __attribute__((unused)) bool ache_is_dir(const char* path) {
  struct stat st;
  return stat(path, &st) == 0 && S_ISDIR(st.st_mode);
}
static __attribute__((unused)) bool ache_is_file(const char* path) {
  struct stat st;
  return stat(path, &st) == 0 && S_ISREG(st.st_mode);
}
/* file_size is the byte size of a regular file, following
   symlinks; -1 for anything else (missing, a directory, a
   fifo, a broken symlink), never a trap, like the probes. */
static __attribute__((unused)) int64_t ache_file_size(const char* path) {
  struct stat st;
  if (stat(path, &st) != 0 || !S_ISREG(st.st_mode)) return -1;
  return (int64_t)st.st_size;
}
/* file_readable is true when the path can be opened for
   reading (access R_OK, following symlinks): the probe a
   program makes before read_file when an unreadable file
   must be a clean false, not read_file's trap. A directory
   with read permission is readable; pair with is_file. */
static __attribute__((unused)) bool ache_file_readable(const char* path) {
  return access(path, R_OK) == 0;
}
/* mkdir creates a single directory level (false if it already
   exists or the parent is missing); remove_file unlinks a file
   or a symlink itself and refuses directories; remove_dir
   removes an empty directory and nothing else (a non-empty
   directory, a file, a symlink even to a directory, and a
   missing path are all false, and there is no recursive form,
   so a program can only remove a directory it emptied itself).
   All return false on any failure, never trap, like write_file. */
static __attribute__((unused)) bool ache_mkdir(const char* path) {
  return mkdir(path, 0777) == 0;
}
/* mkdir_all creates path and every missing parent, like
   mkdir -p: true when path is a directory afterwards, so an
   already-existing directory (or a symlink to one, or "."
   or "/") is true, unlike mkdir. False, never a trap, when
   the path is empty, a component is not a directory (a file
   or a broken symlink), or creation fails. Trailing and
   repeated slashes are fine. */
static __attribute__((unused)) bool ache_mkdir_all(const char* path) {
  if (!path[0]) return false;
  size_t n = strlen(path);
  char* buf = ache_try_malloc(n + 1);
  if (!buf) return false;
  memcpy(buf, path, n + 1);
  while (n > 1 && buf[n - 1] == '/') buf[--n] = 0;
  for (size_t i = 1; i <= n; i++) {
    if (buf[i] != '/' && buf[i] != 0) continue;
    char save = buf[i];
    buf[i] = 0;
    struct stat st;
    if (stat(buf, &st) != 0) {
      if (mkdir(buf, 0777) != 0 &&
          (stat(buf, &st) != 0 || !S_ISDIR(st.st_mode))) {
        free(buf);
        return false;
      }
    } else if (!S_ISDIR(st.st_mode)) {
      free(buf);
      return false;
    }
    buf[i] = save;
  }
  free(buf);
  return true;
}
static __attribute__((unused)) bool ache_remove_file(const char* path) {
  return unlink(path) == 0;
}
static __attribute__((unused)) bool ache_remove_dir(const char* path) {
  return rmdir(path) == 0;
}
/* rename_file moves a file or a symlink itself (the target is
   not followed, a broken symlink moves too) and refuses a
   directory source; the check is best-effort under a racing
   swap. An existing destination file or symlink is replaced,
   a destination directory is false, and crossing filesystems
   is false with no copy fallback. False on any failure,
   never a trap, like write_file. */
static __attribute__((unused)) bool ache_rename_file(const char* from, const char* to) {
  struct stat st;
  if (lstat(from, &st) != 0 || S_ISDIR(st.st_mode)) return false;
  return rename(from, to) == 0;
}
/* copy_file copies a regular file byte for byte, NUL bytes
   included, streaming in chunks so size is not bounded by
   memory: the binary counterpart rename_file cannot be
   across filesystems and read_file/write_file cannot be at
   all (a string holds no NUL). Both paths follow symlinks,
   like read_file/write_file. The source must be a regular
   file and an existing destination must be one too, so a
   fifo never blocks and a device never reports success for
   a copy that went nowhere; the standard-stream names are
   refused outright, as in ache_open_read/write. Copying a
   file onto itself -- same path, a hard link, or a symlink
   to the source -- is false and leaves it untouched, never
   a truncation. A new destination takes the source's
   permission bits (an executable stays executable); an
   existing destination keeps its own, like write_file. A
   new destination is created with the source's bits and
   fchmod'ed to them exactly before the first byte is
   written, so neither the copy in progress nor a partial
   destination is ever readable more widely than the
   source. A
   failure part-way leaves a partial destination, also like
   write_file: there is no temp-file rename, which would
   break symlink destinations. False on any failure, never
   a trap. The checks are best-effort under a racing swap,
   like rename_file. */
static __attribute__((unused)) bool ache_copy_file(const char* from, const char* to) {
  if (!strcmp(from, "/dev/stdin") || !strcmp(from, "/dev/stdout") || !strcmp(from, "/dev/stderr") ||
      !strcmp(to, "/dev/stdin") || !strcmp(to, "/dev/stdout") || !strcmp(to, "/dev/stderr")) return false;
  struct stat sf, st;
  if (stat(from, &sf) != 0 || !S_ISREG(sf.st_mode)) return false;
  int existed = stat(to, &st) == 0;
  if (existed && !S_ISREG(st.st_mode)) return false;
  if (existed && st.st_dev == sf.st_dev && st.st_ino == sf.st_ino) return false;
  FILE* in = fopen(from, "rb");
  if (!in) return false;
  /* O_EXCL tells a destination created here from one that
     was already there, so only a new file takes the
     source's bits. EEXIST after the stat above means a
     broken symlink (the fallback creates its target,
     following it like fopen did) or a file raced into
     place (the fallback truncates it, as before). */
  int fd = existed ? open(to, O_WRONLY | O_CREAT | O_TRUNC, sf.st_mode & 0777)
                   : open(to, O_WRONLY | O_CREAT | O_EXCL, sf.st_mode & 0777);
  if (fd < 0 && !existed && errno == EEXIST)
    fd = open(to, O_WRONLY | O_CREAT | O_TRUNC, sf.st_mode & 0777);
  if (fd < 0) { fclose(in); return false; }
  if (!existed && fchmod(fd, sf.st_mode & 0777) != 0) { close(fd); fclose(in); return false; }
  FILE* out = fdopen(fd, "wb");
  if (!out) { close(fd); fclose(in); return false; }
  char buf[16384];
  int ok = 1;
  for (;;) {
    size_t n = fread(buf, 1, sizeof(buf), in);
    if (n && fwrite(buf, 1, n, out) != n) { ok = 0; break; }
    if (n < sizeof(buf)) { if (ferror(in)) ok = 0; break; }
  }
  if (fclose(in) != 0) ok = 0;
  if (fclose(out) != 0) ok = 0;
  return ok;
}
static __attribute__((unused)) bool ache_make_executable(const char* path) {
  struct stat st;
  if (stat(path, &st) != 0) return false;
  return chmod(path, st.st_mode | 0111) == 0;
}
/* Reading flushes stdout first so a prompt is visible, and an EOF
   clears the stream error/EOF flags: on a terminal Ctrl-D ends
   this read, it must not poison every later one. On a pipe or
   file the next read simply sees EOF again. */
static __attribute__((unused)) const char* ache_read_line(void) {
  fflush(stdout);
  size_t cap = 64, len = 0;
  char* buf = malloc(cap);
  if (!buf) { fprintf(stderr, "read_line: out of memory\n"); exit(1); }
  int c;
  while ((c = getchar()) != EOF) {
    if (c == 0) { fprintf(stderr, "read_line: NUL byte in input\n"); exit(1); }
    if (len + 2 > cap) { cap *= 2; char* nb = realloc(buf, cap); if (!nb) { fprintf(stderr, "read_line: out of memory\n"); exit(1); } buf = nb; }
    buf[len++] = (char)c;
    if (c == '\n') break;
  }
  if (c == EOF && ferror(stdin)) { fprintf(stderr, "read_line: cannot read stdin\n"); exit(2); }
  if (c == EOF) clearerr(stdin);
  buf[len] = 0;
  return buf;
}
static __attribute__((unused)) const char* ache_read_stdin(void) {
  fflush(stdout);
  size_t cap = 8192, len = 0;
  char* buf = malloc(cap);
  if (!buf) { fprintf(stderr, "read_stdin: out of memory\n"); exit(1); }
  /* 64KB chunks, like read_file; the buffer doubles only when
     it fills, and an over-grown one shrinks back at the end. */
  for (;;) {
    if (cap - len < 4097) { while (cap - len < 65537) cap *= 2; char* nb = realloc(buf, cap); if (!nb) { fprintf(stderr, "read_stdin: out of memory\n"); exit(1); } buf = nb; }
    size_t want = cap - len - 1;
    if (want > 65536) want = 65536;
    size_t n = fread(buf + len, 1, want, stdin);
    if (memchr(buf + len, 0, n)) { fprintf(stderr, "read_stdin: NUL byte in input\n"); exit(1); }
    len += n;
    if (n < want) break;
  }
  if (cap - len > 65537) { char* nb = ache_try_realloc(buf, len + 1); if (nb) buf = nb; }
  if (ferror(stdin)) { fprintf(stderr, "read_stdin: cannot read stdin\n"); exit(2); }
  clearerr(stdin);
  buf[len] = 0;
  return buf;
}
static __attribute__((unused)) int64_t ache_now_ms(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_REALTIME, &ts) != 0) { fprintf(stderr, "now_ms: clock failed\n"); exit(1); }
  if (ts.tv_sec > (INT64_MAX - 999) / 1000 || ts.tv_sec < (INT64_MIN + 999) / 1000) { fprintf(stderr, "now_ms: out of range\n"); exit(1); }
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}
static __attribute__((unused)) int64_t ache_monotonic_ms(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) { fprintf(stderr, "monotonic_ms: clock failed\n"); exit(1); }
  if (ts.tv_sec > (INT64_MAX - 999) / 1000) { fprintf(stderr, "monotonic_ms: out of range\n"); exit(1); }
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}
static __attribute__((unused)) void ache_sleep_ms(int64_t ms) {
  if (ms < 0) { fprintf(stderr, "sleep_ms: negative duration\n"); exit(1); }
  struct timespec req;
  req.tv_sec = (time_t)(ms / 1000); req.tv_nsec = (long)(ms % 1000) * 1000000L;
  while (nanosleep(&req, &req) != 0) {
    if (errno != EINTR) { fprintf(stderr, "sleep_ms: sleep failed\n"); exit(1); }
  }
}
static __attribute__((unused)) int64_t ache_abs_int(int64_t x) {
  if (x == INT64_MIN) { fprintf(stderr, "abs: overflow\n"); exit(1); }
  return x < 0 ? -x : x;
}
static __attribute__((unused)) double ache_abs_float(double x) {
  return x < 0 || (x == 0 && 1 / x < 0) ? -x : x;
}
static __attribute__((unused)) int64_t ache_min_int(int64_t a, int64_t b) { return a < b ? a : b; }
static __attribute__((unused)) int64_t ache_max_int(int64_t a, int64_t b) { return a > b ? a : b; }
static __attribute__((unused)) double ache_min_float(double a, double b) {
  if (a != a) return a;
  if (b != b) return b;
  if (a < b) return a;
  if (b < a) return b;
  /* equal: -0.0 is the minimum of the two zeros */
  if (a == 0 && (1 / a < 0 || 1 / b < 0)) return -0.0;
  return a;
}
static __attribute__((unused)) double ache_max_float(double a, double b) {
  if (a != a) return a;
  if (b != b) return b;
  if (a > b) return a;
  if (b > a) return b;
  /* equal: 0.0 is the maximum of the two zeros */
  if (a == 0 && (1 / a > 0 || 1 / b > 0)) return 0.0;
  return a;
}
/* gcd/lcm are exact integer math next to abs/min/max: signs
   are ignored (the work is done on unsigned magnitudes, so
   INT64_MIN is an ordinary input), gcd(0, 0) is 0 and
   lcm(0, x) is 0. A result of 2^63 -- only reachable through
   INT64_MIN -- traps like abs(INT64_MIN) instead of wrapping;
   lcm divides before it multiplies, so a representable
   result never overflows on the way. */
static uint64_t ache_abs_u(int64_t x) { return x < 0 ? (uint64_t)(-(x + 1)) + 1 : (uint64_t)x; }
static uint64_t ache_gcd_u(uint64_t a, uint64_t b) {
  while (b) { uint64_t t = a % b; a = b; b = t; }
  return a;
}
static __attribute__((unused)) int64_t ache_gcd(int64_t a, int64_t b) {
  uint64_t g = ache_gcd_u(ache_abs_u(a), ache_abs_u(b));
  if (g > (uint64_t)INT64_MAX) { fprintf(stderr, "gcd: overflow\n"); exit(1); }
  return (int64_t)g;
}
static __attribute__((unused)) int64_t ache_lcm(int64_t a, int64_t b) {
  if (!a || !b) return 0;
  uint64_t ua = ache_abs_u(a), ub = ache_abs_u(b);
  uint64_t q = ua / ache_gcd_u(ua, ub);
  if (q > (uint64_t)INT64_MAX / ub) { fprintf(stderr, "lcm: overflow\n"); exit(1); }
  return (int64_t)(q * ub);
}
/* clamp is min(max(x, lo), hi), so float NaN propagates and the
   signed-zero rules of min/max carry over; lo > hi traps instead
   of silently picking a bound. signum returns -1, 0 or 1 (both
   zeros are 0); signum of NaN traps, as int has no NaN to return. */
static __attribute__((unused)) int64_t ache_signum_int(int64_t x) {
  return (x > 0) - (x < 0);
}
static __attribute__((unused)) int64_t ache_signum_float(double x) {
  if (x != x) { fprintf(stderr, "signum: nan\n"); exit(1); }
  return (x > 0) - (x < 0);
}
static __attribute__((unused)) int64_t ache_clamp_int(int64_t x, int64_t lo, int64_t hi) {
  if (lo > hi) { fprintf(stderr, "clamp: lo > hi\n"); exit(1); }
  return ache_min_int(ache_max_int(x, lo), hi);
}
static __attribute__((unused)) double ache_clamp_float(double x, double lo, double hi) {
  if (lo > hi) { fprintf(stderr, "clamp: lo > hi\n"); exit(1); }
  return ache_min_float(ache_max_float(x, lo), hi);
}
/* pow_int is exact integer power by squaring; 0^0 is 1, a
   negative exponent traps, and a result outside int64 traps
   instead of wrapping, like abs(INT64_MIN). */
static __attribute__((unused)) int64_t ache_pow_int(int64_t base, int64_t exp) {
  if (exp < 0) { fprintf(stderr, "pow_int: negative exponent\n"); exit(1); }
  int64_t r = 1;
  while (exp > 0) {
    if (exp & 1) {
      __int128 p = (__int128)r * base;
      if (p > INT64_MAX || p < INT64_MIN) { fprintf(stderr, "pow_int: overflow\n"); exit(1); }
      r = (int64_t)p;
    }
    exp >>= 1;
    if (exp > 0) {
      __int128 p = (__int128)base * base;
      if (p > INT64_MAX || p < INT64_MIN) { fprintf(stderr, "pow_int: overflow\n"); exit(1); }
      base = (int64_t)p;
    }
  }
  return r;
}
static __attribute__((unused)) const char* ache_strcat(const char* a, const char* b) {
  size_t la = strlen(a), lb = strlen(b);
  if (!la) return b;
  if (!lb) return a;
  if (lb >= SIZE_MAX - la) { fprintf(stderr, "strcat: result too large\n"); exit(1); }
  char* r = malloc(la + lb + 1);
  memcpy(r, a, la); memcpy(r + la, b, lb + 1);
  ache_len_remember(r, (int64_t)(la + lb)); return r;
}
/* A + chain joins in one allocation through ache_concat: the
   nested ache_strcat form copied the growing prefix once per
   operand and allocated every intermediate, so building a
   string from eight pieces copied it about four times over.
   Lengths are measured once and kept (on the stack for the
   usual short chain) so each piece is copied exactly once. */
static __attribute__((unused)) const char* ache_concat(int n, const char** parts) {
  size_t lens_buf[16];
  size_t* lens = lens_buf;
  if (n > 16) lens = malloc(sizeof(size_t) * (size_t)n);
  size_t total = 0;
  for (int i = 0; i < n; i++) {
    lens[i] = strlen(parts[i]);
    if (lens[i] >= SIZE_MAX - total) { fprintf(stderr, "strcat: result too large\n"); exit(1); }
    total += lens[i];
  }
  char* r = malloc(total + 1);
  size_t off = 0;
  for (int i = 0; i < n; i++) {
    memcpy(r + off, parts[i], lens[i]);
    off += lens[i];
  }
  r[off] = 0;
  if (lens != lens_buf) free(lens);
  ache_len_remember(r, (int64_t)off); return r;
}
AcheArray* ache_v_tkind;
AcheArray* ache_v_ttext;
AcheArray* ache_v_tline;
AcheArray* ache_v_tcol;
int64_t ache_v_tp;
AcheArray* ache_v_nkind;
AcheArray* ache_v_ntext;
AcheArray* ache_v_nchild;
AcheArray* ache_v_nnext;
AcheArray* ache_v_nlast;
AcheArray* ache_v_nflag;
AcheArray* ache_v_nline;
AcheArray* ache_v_ncol;
int64_t ache_v_parse_depth;
AcheArray* ache_v_sym_name;
AcheArray* ache_v_sym_ty;
AcheArray* ache_v_sym_tname;
AcheArray* ache_v_sym_mut;
AcheArray* ache_v_sym_prev;
int64_t ache_v_nsyms;
AcheArray* ache_v_g_name;
AcheArray* ache_v_g_ty;
AcheArray* ache_v_g_tname;
AcheArray* ache_v_g_mut;
AcheArray* ache_v_fn_name;
AcheArray* ache_v_fn_arity_tab;
AcheArray* ache_v_fn_ret;
AcheArray* ache_v_fn_ret_name;
AcheArray* ache_v_fn_params;
AcheArray* ache_v_fn_param_tnames;
AcheArray* ache_v_fn_param_start;
AcheArray* ache_v_st_name;
AcheArray* ache_v_st_arity;
AcheArray* ache_v_fld_name;
AcheArray* ache_v_fld_ty;
AcheArray* ache_v_fld_owner;
AcheArray* ache_v_fld_aux;
AcheArray* ache_v_var_name;
AcheArray* ache_v_var_ty;
AcheArray* ache_v_var_tag;
AcheArray* ache_v_fn_node;
AcheArray* ache_v_st_var_count;
AcheMap* ache_v_g_idx;
int64_t ache_v_globals_visible;
AcheMap* ache_v_fn_idx;
AcheMap* ache_v_st_idx;
AcheMap* ache_v_fld_idx;
AcheMap* ache_v_fld_name_idx;
AcheMap* ache_v_fld_owner_idx;
AcheMap* ache_v_var_idx;
AcheMap* ache_v_sym_idx;
AcheArray* ache_v_node_ty_cache;
AcheArray* ache_v_node_ty_gen;
int64_t ache_v_infer_gen;
int64_t ache_v_infer_gen_counter;
int64_t ache_v_infer_epoch;
AcheArray* ache_v_sym_saved_gen;
AcheArray* ache_v_sym_saved_epoch;
int64_t ache_v_check_node;
int64_t ache_v_loop_depth;
int64_t ache_v_range_ok;
int64_t ache_v_cur_ret_ty;
const char* ache_v_cur_ret_name;
int64_t ache_v_check_depth;
AcheMap* ache_v_reserved_idx;
int64_t ache_v_init_current;
int64_t ache_v_init_depth;
AcheArray* ache_v_init_visited;
int64_t ache_v_init_nvisited;
AcheArray* ache_v_init_scope;
int64_t ache_v_init_nscope;
int64_t ache_v_init_frame_base;
AcheArray* ache_v_bytes;
AcheArray* ache_v_code;
AcheArray* ache_v_labels;
AcheArray* ache_v_fix_pos;
AcheArray* ache_v_fix_label;
AcheArray* ache_v_fix_addend;
bool ache_v_label_error;
int64_t ache_v_rx_len;
int64_t ache_v_data_page;
int64_t ache_v_data_len;
int64_t ache_v_bss_len;
int64_t ache_v_rax;
int64_t ache_v_rcx;
int64_t ache_v_rdx;
int64_t ache_v_rbx;
int64_t ache_v_rsp;
int64_t ache_v_rbp;
int64_t ache_v_rsi;
int64_t ache_v_rdi;
int64_t ache_v_r8;
int64_t ache_v_r9;
int64_t ache_v_r10;
int64_t ache_v_r11;
int64_t ache_v_r12;
int64_t ache_v_r13;
int64_t ache_v_r14;
int64_t ache_v_r15;
AcheArray* ache_v_rt;
int64_t ache_v_rt_count;
AcheArray* ache_v_rt_used;
AcheArray* ache_v_globals_native;
AcheArray* ache_v_global_k;
AcheArray* ache_v_global_mut;
AcheArray* ache_v_functions_native;
AcheArray* ache_v_fn_labels;
AcheArray* ache_v_fn_types;
AcheArray* ache_v_fn_counts;
AcheArray* ache_v_fn_param_at;
AcheArray* ache_v_param_kinds;
int64_t ache_v_cur_ret;
AcheArray* ache_v_local_names;
AcheArray* ache_v_local_k;
AcheArray* ache_v_local_mut;
AcheArray* ache_v_local_slots;
int64_t ache_v_void_ok;
int64_t ache_v_init_phase;
int64_t ache_v_init_global;
AcheArray* ache_v_local_next;
AcheArray* ache_v_local_buckets;
int64_t ache_v_live;
int64_t ache_v_next_slot;
AcheArray* ache_v_pool_words;
AcheArray* ache_v_pool_ids;
AcheArray* ache_v_fn_next;
AcheArray* ache_v_fn_buckets;
AcheArray* ache_v_glob_next;
AcheArray* ache_v_glob_buckets;
int64_t ache_v_loop_end;
int64_t ache_v_loop_next;
bool ache_v_runtime_needed;
int64_t ache_v_cc_decl_count;
AcheArray* ache_v_struct_names;
AcheArray* ache_v_struct_field_at;
AcheArray* ache_v_struct_field_count;
AcheArray* ache_v_field_names;
AcheArray* ache_v_field_kinds;
AcheArray* ache_v_enum_names;
AcheArray* ache_v_enum_var_at;
AcheArray* ache_v_enum_var_count;
AcheArray* ache_v_var_names;
AcheArray* ache_v_var_kinds;
AcheArray* ache_v_copy_stack;
int64_t ache_v_copy_depth;
AcheArray* ache_v_cycle_marks;
AcheMap* ache_v_struct_idx;
AcheMap* ache_v_enum_idx;
AcheMap* ache_v_field_idx;
AcheMap* ache_v_variant_idx;
AcheArray* ache_v_trap_texts;
AcheArray* ache_v_trap_labels;
AcheArray* ache_v_ache_native_cc_pool;
int64_t ache_v_ache_native_cc_sp;
int64_t ache_v_ache_native_cc_out_exp;
AcheArray* ache_v_float_runtime_chunks;
AcheMap* ache_v_top_names;
bool ache_u_is_ident_start(int64_t);
int64_t ache_u_hex_value(int64_t);
const char* ache_u_keyword_text(const char*, int64_t, int64_t, int64_t);
bool ache_u_is_single_op(int64_t);
const char* ache_u_esc(const char*);
void ache_u_lex_error(int64_t, int64_t, const char*);
void ache_u_push_tok(const char*, int64_t, int64_t, const char*);
void ache_u_lex_all(const char*);
const char* ache_u_cur_kind();
const char* ache_u_cur_text();
bool ache_u_is_op(const char*);
bool ache_u_is_kw(const char*);
void ache_u_die(const char*);
void ache_u_expect_op(const char*);
const char* ache_u_expect_ident();
int64_t ache_u_new_node(const char*, const char*);
void ache_u_add_child(int64_t, int64_t);
void ache_u_depth_enter();
int64_t ache_u_parse_primary();
int64_t ache_u_parse_postfix();
int64_t ache_u_parse_unary();
bool ache_u_is_bin_op(int64_t, const char*);
int64_t ache_u_parse_level(int64_t);
int64_t ache_u_parse_expr();
int64_t ache_u_parse_let();
int64_t ache_u_parse_stmt();
int64_t ache_u_parse_block();
int64_t ache_u_parse_program();
int64_t ache_u_global_find(const char*);
int64_t ache_u_global_lookup(const char*);
int64_t ache_u_fn_find(const char*);
int64_t ache_u_st_find(const char*);
int64_t ache_u_fld_find(const char*, const char*);
int64_t ache_u_var_find(const char*, const char*);
void ache_u_check_die(const char*, const char*);
int64_t ache_u_local_find(const char*);
void ache_u_infer_gen_bump();
void ache_u_locals_truncate(int64_t);
void ache_u_sym_add(const char*, int64_t, const char*, int64_t);
int64_t ache_u_sym_find_ty(const char*);
int64_t ache_u_lookup_mutable(const char*);
bool ache_u_expr_aliases_immutable(int64_t, const char*);
int64_t ache_u_struct_arity(const char*);
bool ache_u_is_struct(const char*);
bool ache_u_is_enum(const char*);
int64_t ache_u_variant_tag(const char*, const char*);
int64_t ache_u_variant_payload(const char*, const char*);
int64_t ache_u_type_of_name(const char*);
int64_t ache_u_child_at(int64_t, int64_t);
int64_t ache_u_builtin_ret(const char*);
int64_t ache_u_infer(int64_t);
int64_t ache_u_infer_compute(int64_t);
void ache_u_register_structs(int64_t);
int64_t ache_u_fn_arity(const char*);
bool ache_u_is_reserved(const char*);
const char* ache_u_expr_type_name(int64_t);
void ache_u_check_same_type_name(int64_t, const char*, const char*, const char*);
void ache_u_check_mutable_place(int64_t, const char*, const char*, const char*);
void ache_u_check_stmt(int64_t);
void ache_u_check_block(int64_t);
bool ache_u_is_assign_op(const char*);
int64_t ache_u_builtin_arity(const char*);
int64_t ache_u_builtin_arg_ty(const char*, int64_t);
void ache_u_check_call(int64_t);
const char* ache_u_pattern_key(int64_t);
void ache_u_check_int_lit(int64_t, bool);
void ache_u_check_expr(int64_t);
void ache_u_check_expr_inner(int64_t);
bool ache_u_is_lit_bool(int64_t, const char*);
bool ache_u_has_own_break(int64_t);
bool ache_u_stmt_returns(int64_t);
bool ache_u_block_returns(int64_t);
void ache_u_init_scope_push(const char*);
bool ache_u_init_in_scope(const char*);
void ache_u_init_walk_fn(int64_t);
void ache_u_init_walk(int64_t);
void ache_u_check_global_init_reach(int64_t, int64_t);
void ache_u_check_program(int64_t);
void ache_u_push_u8(int64_t);
void ache_u_push_u16(int64_t);
void ache_u_push_u32(int64_t);
void ache_u_push_u64(int64_t);
void ache_u_push_zeros(int64_t);
const char* ache_u_esc_path(const char*);
void ache_u_emit_u8(int64_t);
void ache_u_emit_u32(int64_t);
void ache_u_emit_u64(int64_t);
void ache_u_emit_bytes(const char*);
void ache_u_emit_rex(bool, bool, bool, bool);
void ache_u_emit_modrm(int64_t, int64_t, int64_t);
int64_t ache_u_label_new();
void ache_u_label_define(int64_t);
void ache_u_emit_rel32_add(int64_t, int64_t);
void ache_u_emit_rel32(int64_t);
bool ache_u_patch_labels();
void ache_u_emit_mov_imm32(int64_t, int64_t);
void ache_u_emit_lea_rip_add(int64_t, int64_t, int64_t);
void ache_u_emit_lea_rip(int64_t, int64_t);
void ache_u_emit_mov_load_rip_add(int64_t, int64_t, int64_t);
void ache_u_emit_mov_load_rip(int64_t, int64_t);
void ache_u_emit_mov_store_rip_add(int64_t, int64_t, int64_t);
void ache_u_emit_mov_store_rip(int64_t, int64_t);
void ache_u_emit_syscall();
void ache_u_emit_push(int64_t);
void ache_u_emit_pop(int64_t);
void ache_u_emit_mov_rr(int64_t, int64_t);
void ache_u_emit_mov_load_mem(int64_t, int64_t, int64_t);
void ache_u_emit_mov_store_mem(int64_t, int64_t, int64_t);
void ache_u_emit_mov_load_rbp(int64_t, int64_t);
void ache_u_emit_mov_store_rbp(int64_t, int64_t);
void ache_u_emit_add_rr(int64_t, int64_t);
void ache_u_emit_sub_rr(int64_t, int64_t);
void ache_u_emit_cmp_rr(int64_t, int64_t);
void ache_u_emit_jmp(int64_t);
void ache_u_emit_jcc(int64_t, int64_t);
void ache_u_emit_sub_rsp(int64_t);
void ache_u_emit_call(int64_t);
void ache_u_emit_call_reg(int64_t);
void ache_u_emit_jmp_reg(int64_t);
void ache_u_emit_lea_mem(int64_t, int64_t, int64_t);
void ache_u_emit_lea_rbp(int64_t, int64_t);
void ache_u_emit_xor_rr(int64_t, int64_t);
void ache_u_emit_test_rr(int64_t, int64_t);
void ache_u_emit_neg_rr(int64_t);
void ache_u_emit_dec_rr(int64_t);
void ache_u_emit_div_rr(int64_t);
void ache_u_emit_add_imm8(int64_t, int64_t);
void ache_u_emit_mov_byte_mem_imm(int64_t, int64_t);
void ache_u_emit_mov_byte_mem_reg(int64_t, int64_t);
void ache_u_emit_mov_byte_store_mem_imm(int64_t, int64_t, int64_t);
void ache_u_emit_mov_byte_store_mem_reg(int64_t, int64_t, int64_t);
void ache_u_emit_mov_imm64(int64_t, int64_t, int64_t);
void ache_u_emit_mov_imm32_sext(int64_t, int64_t);
void ache_u_emit_mov_imm(int64_t, int64_t);
void ache_u_emit_imul_rr(int64_t, int64_t);
void ache_u_emit_imul_imm8(int64_t, int64_t, int64_t);
void ache_u_emit_imul_imm32(int64_t, int64_t, int64_t);
void ache_u_emit_cqo();
void ache_u_emit_idiv_rr(int64_t);
void ache_u_emit_and_rr(int64_t, int64_t);
void ache_u_emit_or_rr(int64_t, int64_t);
void ache_u_emit_shift_cl(int64_t, int64_t);
void ache_u_emit_shift_imm8(int64_t, int64_t, int64_t);
void ache_u_emit_cmp_imm8(int64_t, int64_t);
void ache_u_emit_setcc(int64_t, int64_t);
void ache_u_emit_alu_imm32(int64_t, int64_t, int64_t);
void ache_u_emit_movzx_byte_rip(int64_t, int64_t);
void ache_u_emit_movzx_byte_mem(int64_t, int64_t, int64_t);
void ache_u_emit_sib(int64_t, int64_t, int64_t);
void ache_u_emit_mov_load_indexed(int64_t, int64_t, int64_t, int64_t, int64_t);
void ache_u_emit_mov_store_indexed(int64_t, int64_t, int64_t, int64_t, int64_t);
void ache_u_emit_movzx_byte_indexed(int64_t, int64_t, int64_t, int64_t, int64_t);
void ache_u_emit_lea_indexed(int64_t, int64_t, int64_t, int64_t, int64_t);
void ache_u_emit_not_rr(int64_t);
void ache_u_emit_inc_rr(int64_t);
void ache_u_emit_leave();
void ache_u_emit_ret();
int64_t ache_u_arg_reg(int64_t);
int64_t ache_u_frame_bytes(int64_t);
int64_t ache_u_slot_disp(int64_t);
int64_t ache_u_stack_arg_disp(int64_t);
void ache_u_emit_prologue(int64_t);
void ache_u_emit_epilogue();
void ache_u_emit_spill_args(int64_t);
void ache_u_emit_add_rsp(int64_t);
void ache_u_emit_trap_stub(int64_t, int64_t, int64_t);
void ache_u_emit_div_checked(int64_t, int64_t);
void ache_u_emit_mod_checked(int64_t);
void ache_u_emit_shift_checked(int64_t, int64_t);
void ache_u_emit_write_all();
void ache_u_emit_arena_alloc(int64_t, int64_t, int64_t);
void ache_u_emit_memcpy();
void ache_u_emit_memset();
void ache_u_emit_memcmp();
void ache_u_emit_strlen();
void ache_u_emit_strcat(int64_t, int64_t, int64_t, int64_t);
void ache_u_emit_strcmp();
void ache_u_emit_print_str(int64_t, int64_t);
void ache_u_emit_byte_at(int64_t, int64_t);
void ache_u_emit_slice(int64_t, int64_t, int64_t, int64_t);
void ache_u_emit_chr(int64_t, int64_t);
void ache_u_emit_str(int64_t, int64_t);
void ache_u_emit_parse_int(int64_t, int64_t, bool);
void ache_u_emit_starts_with(int64_t, int64_t);
void ache_u_emit_ends_with(int64_t, int64_t);
void ache_u_emit_is_digit();
void ache_u_emit_is_hex_digit();
void ache_u_emit_is_alpha();
void ache_u_emit_is_space();
void ache_u_emit_case(int64_t, int64_t, bool);
void ache_u_emit_trim(int64_t, int64_t, int64_t);
void ache_u_emit_kmp(int64_t, int64_t, int64_t);
void ache_u_emit_index_of(int64_t, int64_t);
void ache_u_emit_contains(int64_t);
void ache_u_emit_index_of_from(int64_t, int64_t, int64_t);
void ache_u_emit_last_index_of(int64_t, int64_t);
void ache_u_emit_count(int64_t, int64_t);
void ache_u_emit_repeat(int64_t, int64_t, int64_t, int64_t, int64_t);
void ache_u_emit_trim_chars(int64_t, int64_t, int64_t);
void ache_u_emit_pad(int64_t, int64_t, int64_t, int64_t, int64_t, bool);
void ache_u_emit_replace(int64_t, int64_t, int64_t, int64_t);
void ache_u_emit_path_join(int64_t, int64_t, int64_t, int64_t);
void ache_u_emit_path_dir(int64_t, int64_t);
void ache_u_emit_path_base(int64_t, int64_t);
void ache_u_emit_path_ext_stem(int64_t, int64_t, bool);
void ache_u_emit_stat_probe(int64_t);
void ache_u_emit_fs_op(int64_t);
void ache_u_emit_clock_ms(int64_t, int64_t, int64_t);
void ache_u_emit_sleep_ms(int64_t, int64_t);
void ache_u_build();
void ache_u_fail_native(const char*);
int64_t ache_u_trap(const char*);
int64_t ache_u_pool(const char*);
void ache_u_emit_pool_word(const char*);
int64_t ache_u_storage();
int64_t ache_u_save_result();
int64_t ache_u_name_hash(const char*);
int64_t ache_u_bucket_of(const char*, int64_t);
void ache_u_locals_truncate_native(int64_t);
void ache_u_native_local(const char*, int64_t, int64_t, int64_t);
int64_t ache_u_native_find(const char*);
bool ache_u_is_cc_name(const char*);
bool ache_u_has_rt_prefix(const char*);
void ache_u_check_decl_name(const char*);
bool ache_u_local_shadows(const char*);
void ache_u_check_mutable(const char*, const char*);
int64_t ache_u_native_fn(const char*);
void ache_u_build_name_indexes();
int64_t ache_u_parse_int_literal(const char*, bool);
int64_t ache_u_as_int(const char*);
const char* ache_u_literal_bytes(const char*);
int64_t ache_u_ache_native_cc_big_alloc();
void ache_u_ache_native_cc_big_free();
void ache_u_ache_native_cc_big_trim(int64_t);
void ache_u_ache_native_cc_big_copy(int64_t, int64_t);
void ache_u_ache_native_cc_big_set(int64_t, int64_t);
void ache_u_ache_native_cc_big_mul_small(int64_t, int64_t);
void ache_u_ache_native_cc_big_add_small(int64_t, int64_t);
void ache_u_ache_native_cc_big_mul_pow10(int64_t, int64_t);
void ache_u_ache_native_cc_big_mul_pow5(int64_t, int64_t);
int64_t ache_u_ache_native_cc_big_bitlen(int64_t);
int64_t ache_u_ache_native_cc_big_cmp(int64_t, int64_t);
void ache_u_ache_native_cc_big_sub(int64_t, int64_t);
void ache_u_ache_native_cc_big_shl(int64_t, int64_t);
int64_t ache_u_ache_native_cc_big_divmod_small(int64_t, int64_t);
const char* ache_u_ache_native_cc_big_digits(int64_t);
int64_t ache_u_ache_native_cc_cmp_scaled(int64_t, int64_t, int64_t);
int64_t ache_u_ache_native_cc_parse_core(const char*, int64_t, bool, bool);
bool ache_u_ache_native_cc_is_space(int64_t);
int64_t ache_u_ache_native_cc_parse_float(const char*);
void ache_u_register_rt_fn(const char*, int64_t, const char*);
void ache_u_register_float_runtime();
int64_t ache_u_find_struct(const char*);
int64_t ache_u_find_enum(const char*);
int64_t ache_u_native_type(const char*);
int64_t ache_u_field_index(int64_t, const char*);
int64_t ache_u_variant_index(int64_t, const char*);
void ache_u_emit_copy_value(int64_t);
void ache_u_emit_movq_xmm_gp(int64_t, int64_t);
void ache_u_emit_movq_gp_xmm(int64_t, int64_t);
void ache_u_emit_sse_rr(int64_t, int64_t, int64_t);
void ache_u_emit_ucomisd(int64_t, int64_t);
void ache_u_emit_cvtsi2sd(int64_t, int64_t);
void ache_u_emit_cvttsd2si(int64_t, int64_t);
void ache_u_load_float_operand(int64_t, int64_t, int64_t);
void ache_u_when_zero(int64_t);
int64_t ache_u_compare_code(const char*);
void ache_u_call_rt(int64_t);
void ache_u_rt_dep(int64_t, int64_t);
void ache_u_close_rt();
int64_t ache_u_combine(const char*, int64_t, int64_t);
int64_t ache_u_array_address(int64_t);
int64_t ache_u_field_chain_kind(int64_t);
int64_t ache_u_field_offset(int64_t);
void ache_u_emit_chain_value(int64_t);
void ache_u_emit_field_address(int64_t);
int64_t ache_u_bin_native(int64_t);
bool ache_u_native_aliases_immutable(int64_t, const char*);
void ache_u_native_check_assign_alias(int64_t, const char*);
int64_t ache_u_native_arity(const char*);
void ache_u_check_arity(const char*, int64_t, int64_t);
void ache_u_check_stmt_call(const char*, int64_t);
void ache_u_check_target(const char*, int64_t);
bool ache_u_name_is_var(const char*);
int64_t ache_u_construct_enum(int64_t, int64_t, int64_t);
int64_t ache_u_enum_ctor_native(int64_t);
int64_t ache_u_struct_ctor_native(int64_t, int64_t);
void ache_u_emit_abs_u(int64_t, int64_t);
void ache_u_emit_gcd_loop();
int64_t ache_u_call_native(int64_t, int64_t);
int64_t ache_u_float_literal_bits(const char*, bool);
int64_t ache_u_match_int_value(int64_t);
int64_t ache_u_match_native(int64_t);
int64_t ache_u_expr_native(int64_t);
void ache_u_loop_native(int64_t);
void ache_u_stmt_native(int64_t);
void ache_u_native_time();
void ache_u_emit_sift_down_int();
void ache_u_emit_heapsort(int64_t);
void ache_u_native_sort();
void ache_u_native_stdin();
void ache_u_emit_push_piece(int64_t, int64_t, int64_t, int64_t);
void ache_u_native_split();
void ache_u_native_arrays();
void ache_u_emit_element_address(int64_t);
void ache_u_emit_stderr_cstr(int64_t);
void ache_u_native_arr();
void ache_u_emit_err_text(const char*);
void ache_u_emit_err_slot(int64_t);
void ache_u_emit_exit(int64_t);
void ache_u_emit_err_escaped(int64_t);
void ache_u_emit_exit_naming(const char*, int64_t, int64_t);
void ache_u_native_io();
void ache_u_emit_xorshift33();
void ache_u_emit_map_lookup(int64_t);
void ache_u_emit_elem_swap(int64_t, int64_t, int64_t);
void ache_u_emit_sift_down();
void ache_u_native_maps();
void ache_u_native_str1();
void ache_u_native_str2();
void ache_u_native_str3();
void ache_u_native_str4();
void ache_u_native_path();
void ache_u_native_env();
void ache_u_native_dir();
void ache_u_native_runtime();
int64_t ache_u_alt_stack_at();
int64_t ache_u_reserve_frame();
void ache_u_close_frame(int64_t);
void ache_u_check_top_name(const char*);
void ache_u_check_acyclic(int64_t);
void ache_u_collect_native(int64_t);
void ache_u_lower_fn_body(int64_t);
void ache_u_lower_program(int64_t);
const char* ache_u_cli_usage();
void ache_u_cli_usage_error();
void ache_u_cli_unknown(const char*, const char*);
bool ache_u_cli_is_flag(const char*);
const char* ache_u_cli_normalize(const char*);
const char* ache_u_cli_default_output(const char*);
void ache_u_cli_remove(const char*);
void ache_u_cli_cannot_write(const char*, const char*);
const char* ache_u_cli_dir_prefix(const char*);
const char* ache_u_cli_tmp_candidate(const char*, int64_t);
void ache_u_cli_build(const char*, const char*);
int ache_native_main(int argc, char** argv);
bool ache_u_is_ident_start(__attribute__((unused)) int64_t ache_v_c) {
return ((((ache_v_c >= 65LL) && (ache_v_c <= 90LL)) || ((ache_v_c >= 97LL) && (ache_v_c <= 122LL))) || (ache_v_c == 95LL));
}
int64_t ache_u_hex_value(__attribute__((unused)) int64_t ache_v_c) {
if ((ache_v_c >= 97LL)) {
return ((int64_t)((uint64_t)(ache_v_c) - (uint64_t)(87LL)));
}
if ((ache_v_c >= 65LL)) {
return ((int64_t)((uint64_t)(ache_v_c) - (uint64_t)(55LL)));
}
return ((int64_t)((uint64_t)(ache_v_c) - (uint64_t)(48LL)));
}
const char* ache_u_keyword_text(__attribute__((unused)) const char* ache_v_src, __attribute__((unused)) int64_t ache_v_start, __attribute__((unused)) int64_t ache_v_word_len, __attribute__((unused)) int64_t ache_v_first) {
if (((ache_v_word_len > 8LL) || (ache_v_word_len < 2LL))) {
return "";
}
if ((ache_v_word_len == 2LL)) {
int64_t ache_v_a = ache_v_first; (void)ache_v_a;
if ((ache_v_a == 102LL)) {
if ((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))) == 110LL)) {
return "fn";
}
}
else if ((ache_v_a == 105LL)) {
int64_t ache_v_b = ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))); (void)ache_v_b;
if ((ache_v_b == 102LL)) {
return "if";
}
if ((ache_v_b == 110LL)) {
return "in";
}
}
}
else if ((ache_v_word_len == 3LL)) {
int64_t ache_v_a = ache_v_first; (void)ache_v_a;
if ((ache_v_a == 108LL)) {
if (((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))) == 101LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 116LL))) {
return "let";
}
}
else if ((ache_v_a == 109LL)) {
if (((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))) == 117LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 116LL))) {
return "mut";
}
}
else if ((ache_v_a == 102LL)) {
if (((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))) == 111LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 114LL))) {
return "for";
}
}
else if ((ache_v_a == 117LL)) {
if (((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))) == 115LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 101LL))) {
return "use";
}
}
else if ((ache_v_a == 110LL)) {
if (((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))) == 105LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 108LL))) {
return "nil";
}
}
}
else if ((ache_v_word_len == 4LL)) {
int64_t ache_v_a = ache_v_first; (void)ache_v_a;
if ((ache_v_a == 101LL)) {
int64_t ache_v_b = ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))); (void)ache_v_b;
if ((ache_v_b == 108LL)) {
if (((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 115LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(3LL)))) == 101LL))) {
return "else";
}
}
else if ((ache_v_b == 110LL)) {
if (((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 117LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(3LL)))) == 109LL))) {
return "enum";
}
}
}
else if ((ache_v_a == 116LL)) {
if ((((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))) == 114LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 117LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(3LL)))) == 101LL))) {
return "true";
}
}
}
else if ((ache_v_word_len == 5LL)) {
int64_t ache_v_a = ache_v_first; (void)ache_v_a;
if ((ache_v_a == 119LL)) {
if (((((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))) == 104LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 105LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(3LL)))) == 108LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(4LL)))) == 101LL))) {
return "while";
}
}
else if ((ache_v_a == 109LL)) {
if (((((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))) == 97LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 116LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(3LL)))) == 99LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(4LL)))) == 104LL))) {
return "match";
}
}
else if ((ache_v_a == 102LL)) {
if (((((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))) == 97LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 108LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(3LL)))) == 115LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(4LL)))) == 101LL))) {
return "false";
}
}
else if ((ache_v_a == 98LL)) {
if (((((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))) == 114LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 101LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(3LL)))) == 97LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(4LL)))) == 107LL))) {
return "break";
}
}
}
else if ((ache_v_word_len == 6LL)) {
int64_t ache_v_a = ache_v_first; (void)ache_v_a;
if ((ache_v_a == 114LL)) {
if ((((((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))) == 101LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 116LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(3LL)))) == 117LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(4LL)))) == 114LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(5LL)))) == 110LL))) {
return "return";
}
}
else if ((ache_v_a == 115LL)) {
if ((((((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))) == 116LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 114LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(3LL)))) == 117LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(4LL)))) == 99LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(5LL)))) == 116LL))) {
return "struct";
}
}
}
else if ((ache_v_word_len == 8LL)) {
if (((((((((ache_v_first == 99LL) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(1LL)))) == 111LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(2LL)))) == 110LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(3LL)))) == 116LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(4LL)))) == 105LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(5LL)))) == 110LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(6LL)))) == 117LL)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_start) + (uint64_t)(7LL)))) == 101LL))) {
return "continue";
}
}
return "";
}
bool ache_u_is_single_op(__attribute__((unused)) int64_t ache_v_c) {
return ((((((((((ache_v_c == 33LL) || (((ache_v_c >= 37LL) && (ache_v_c <= 47LL)) && (ache_v_c != 39LL))) || ((ache_v_c >= 58LL) && (ache_v_c <= 63LL))) || (ache_v_c == 91LL)) || (ache_v_c == 93LL)) || (ache_v_c == 94LL)) || (ache_v_c == 123LL)) || (ache_v_c == 124LL)) || (ache_v_c == 125LL)) || (ache_v_c == 126LL));
}
const char* ache_u_esc(__attribute__((unused)) const char* ache_v_s) {
int64_t ache_v_n = ache_str_len(ache_v_s); (void)ache_v_n;
int64_t ache_v_i = 0LL; (void)ache_v_i;
while ((ache_v_i < ache_v_n)) {
int64_t ache_v_c = ache_byte_at(ache_v_s, ache_v_i); (void)ache_v_c;
if (((ache_v_c < 32LL) || (ache_v_c == 127LL))) {
break;
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
if ((ache_v_i == ache_v_n)) {
return ache_v_s;
}
const char* ache_v_hex = "0123456789abcdef"; (void)ache_v_hex;
AcheArray* ache_v_parts = ache_split("", ","); (void)ache_v_parts;
int64_t ache_v_start = 0LL; (void)ache_v_start;
while ((ache_v_i < ache_v_n)) {
int64_t ache_v_c = ache_byte_at(ache_v_s, ache_v_i); (void)ache_v_c;
if (((ache_v_c < 32LL) || (ache_v_c == 127LL))) {
if ((ache_v_i > ache_v_start)) {
(void)(({ AcheArray* _a0 = ache_v_parts; const char* _a1 = ache_slice(ache_v_s, ache_v_start, ache_v_i); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
(void)(({ AcheArray* _a0 = ache_v_parts; const char* _a1 = ({ const char* _a1 = ({ const char* _a0 = ache_v_hex; int64_t _a1 = (ache_v_c / 16LL); int64_t _a2 = ((int64_t)((uint64_t)((ache_v_c / 16LL)) + (uint64_t)(1LL))); ache_slice(_a0, _a1, _a2); }); const char* _a2 = ({ const char* _a0 = ache_v_hex; int64_t _a1 = (ache_v_c % 16LL); int64_t _a2 = ((int64_t)((uint64_t)((ache_v_c % 16LL)) + (uint64_t)(1LL))); ache_slice(_a0, _a1, _a2); }); ache_concat(3, (const char*[]){"\\x", _a1, _a2}); }); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
(void)((ache_v_start = ache_v_i));
}
else {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
if ((ache_v_start < ache_v_n)) {
(void)(({ AcheArray* _a0 = ache_v_parts; const char* _a1 = ache_slice(ache_v_s, ache_v_start, ache_v_n); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
return ache_join(ache_v_parts, "");
}
void ache_u_lex_error(__attribute__((unused)) int64_t ache_v_line, __attribute__((unused)) int64_t ache_v_col, __attribute__((unused)) const char* ache_v_msg) {
(void)(({ const char* _ache_eprint_v = ({ const char* _a1 = ache_str(ache_v_line); const char* _a3 = ache_str(ache_v_col); const char* _a5 = ache_v_msg; ache_concat(6, (const char*[]){"error ", _a1, ":", _a3, " ", _a5}); }); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(1LL));
}
void ache_u_push_tok(__attribute__((unused)) const char* ache_v_kind, __attribute__((unused)) int64_t ache_v_line, __attribute__((unused)) int64_t ache_v_col, __attribute__((unused)) const char* ache_v_text) {
(void)(ache_arr_push(ache_v_tkind, (int64_t)(uintptr_t)(ache_v_kind)));
(void)(ache_arr_push(ache_v_ttext, (int64_t)(uintptr_t)(ache_v_text)));
(void)(ache_arr_push(ache_v_tline, (int64_t)(uintptr_t)(ache_v_line)));
(void)(ache_arr_push(ache_v_tcol, (int64_t)(uintptr_t)(ache_v_col)));
}
void ache_u_lex_all(__attribute__((unused)) const char* ache_v_src) {
int64_t ache_v_n = ache_str_len(ache_v_src); (void)ache_v_n;
int64_t ache_v_i = 0LL; (void)ache_v_i;
int64_t ache_v_line = 1LL; (void)ache_v_line;
int64_t ache_v_col = 1LL; (void)ache_v_col;
if (((((ache_v_n >= 3LL) && (ache_byte_at(ache_v_src, 0LL) == 239LL)) && (ache_byte_at(ache_v_src, 1LL) == 187LL)) && (ache_byte_at(ache_v_src, 2LL) == 191LL))) {
(void)((ache_v_i = 3LL));
}
while ((ache_v_i < ache_v_n)) {
int64_t ache_v_c = ache_byte_at(ache_v_src, ache_v_i); (void)ache_v_c;
if ((ache_v_c == 0LL)) {
(void)(({ const char* _ache_eprint_v = ache_strcat("error: NUL byte in ", ache_u_esc(ache_arg(1LL))); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(1LL));
}
else if ((ache_v_c == 10LL)) {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_line; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_line = _v; _v; }));
(void)((ache_v_col = 1LL));
}
else if ((ache_v_c == 13LL)) {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
if (((ache_v_i < ache_v_n) && (ache_byte_at(ache_v_src, ache_v_i) == 10LL))) {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
(void)(({ int64_t _v = ache_v_line; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_line = _v; _v; }));
(void)((ache_v_col = 1LL));
}
else if (((ache_v_c == 32LL) || (ache_v_c == 9LL))) {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_col = _v; _v; }));
}
else if ((((ache_v_c == 47LL) && (((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL))) < ache_v_n)) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL)))) == 47LL))) {
while ((((ache_v_i < ache_v_n) && (ache_byte_at(ache_v_src, ache_v_i) != 10LL)) && (ache_byte_at(ache_v_src, ache_v_i) != 13LL))) {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_col = _v; _v; }));
}
}
else if (ache_u_is_ident_start(ache_v_c)) {
int64_t ache_v_start = ache_v_i; (void)ache_v_start;
int64_t ache_v_scol = ache_v_col; (void)ache_v_scol;
while (((ache_v_i < ache_v_n) && (ache_u_is_ident_start(ache_byte_at(ache_v_src, ache_v_i)) || ache_is_digit(ache_byte_at(ache_v_src, ache_v_i))))) {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_col = _v; _v; }));
}
const char* ache_v_kw = ache_u_keyword_text(ache_v_src, ache_v_start, ((int64_t)((uint64_t)(ache_v_i) - (uint64_t)(ache_v_start))), ache_v_c); (void)ache_v_kw;
if ((strcmp(ache_v_kw, "") != 0)) {
(void)(ache_u_push_tok("KW", ache_v_line, ache_v_scol, ache_v_kw));
}
else {
(void)(({ const char* _a0 = "IDENT"; int64_t _a1 = ache_v_line; int64_t _a2 = ache_v_scol; const char* _a3 = ache_slice(ache_v_src, ache_v_start, ache_v_i); ache_u_push_tok(_a0, _a1, _a2, _a3); }));
}
}
else if (ache_is_digit(ache_v_c)) {
int64_t ache_v_start = ache_v_i; (void)ache_v_start;
int64_t ache_v_scol = ache_v_col; (void)ache_v_scol;
bool ache_v_is_float = false; (void)ache_v_is_float;
if ((((ache_v_c == 48LL) && (((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL))) < ache_v_n)) && ((ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL)))) == 120LL) || (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL)))) == 88LL)))) {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(2LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(2LL)); ache_v_col = _v; _v; }));
int64_t ache_v_digits = 0LL; (void)ache_v_digits;
while (((ache_v_i < ache_v_n) && (ache_is_hex_digit(ache_byte_at(ache_v_src, ache_v_i)) || (ache_byte_at(ache_v_src, ache_v_i) == 95LL)))) {
if ((ache_byte_at(ache_v_src, ache_v_i) != 95LL)) {
(void)(({ int64_t _v = ache_v_digits; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_digits = _v; _v; }));
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_col = _v; _v; }));
}
if ((ache_v_digits == 0LL)) {
(void)(ache_u_lex_error(ache_v_line, ache_v_scol, "invalid hex literal"));
}
}
else {
while (((ache_v_i < ache_v_n) && (ache_is_digit(ache_byte_at(ache_v_src, ache_v_i)) || (ache_byte_at(ache_v_src, ache_v_i) == 95LL)))) {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_col = _v; _v; }));
}
if ((((((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL))) < ache_v_n) && (ache_byte_at(ache_v_src, ache_v_i) == 46LL)) && ache_is_digit(ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL))))))) {
(void)((ache_v_is_float = true));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_col = _v; _v; }));
while (((ache_v_i < ache_v_n) && ache_is_digit(ache_byte_at(ache_v_src, ache_v_i)))) {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_col = _v; _v; }));
}
}
if (((ache_v_i < ache_v_n) && ((ache_byte_at(ache_v_src, ache_v_i) == 101LL) || (ache_byte_at(ache_v_src, ache_v_i) == 69LL)))) {
int64_t ache_v_j = ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL))); (void)ache_v_j;
if (((ache_v_j < ache_v_n) && ((ache_byte_at(ache_v_src, ache_v_j) == 43LL) || (ache_byte_at(ache_v_src, ache_v_j) == 45LL)))) {
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
if (((ache_v_j < ache_v_n) && ache_is_digit(ache_byte_at(ache_v_src, ache_v_j)))) {
(void)((ache_v_is_float = true));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(((int64_t)((uint64_t)(ache_v_j) - (uint64_t)(ache_v_i))))); ache_v_col = _v; _v; }));
(void)((ache_v_i = ache_v_j));
while (((ache_v_i < ache_v_n) && (ache_is_digit(ache_byte_at(ache_v_src, ache_v_i)) || (ache_byte_at(ache_v_src, ache_v_i) == 95LL)))) {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_col = _v; _v; }));
}
}
}
}
if (ache_v_is_float) {
(void)(({ const char* _a0 = "FLOAT"; int64_t _a1 = ache_v_line; int64_t _a2 = ache_v_scol; const char* _a3 = ache_slice(ache_v_src, ache_v_start, ache_v_i); ache_u_push_tok(_a0, _a1, _a2, _a3); }));
}
else {
(void)(({ const char* _a0 = "INT"; int64_t _a1 = ache_v_line; int64_t _a2 = ache_v_scol; const char* _a3 = ache_slice(ache_v_src, ache_v_start, ache_v_i); ache_u_push_tok(_a0, _a1, _a2, _a3); }));
}
}
else if ((ache_v_c == 34LL)) {
int64_t ache_v_start = ache_v_i; (void)ache_v_start;
int64_t ache_v_scol = ache_v_col; (void)ache_v_scol;
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_col = _v; _v; }));
bool ache_v_closed = false; (void)ache_v_closed;
while (((ache_v_i < ache_v_n) && (!ache_v_closed))) {
if ((ache_byte_at(ache_v_src, ache_v_i) == 10LL)) {
(void)((ache_v_i = ache_v_n));
}
else if ((ache_byte_at(ache_v_src, ache_v_i) == 92LL)) {
if (((((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL))) < ache_v_n) && (ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL)))) != 10LL))) {
int64_t ache_v_e = ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL)))); (void)ache_v_e;
if ((((((ache_v_e != 110LL) && (ache_v_e != 116LL)) && (ache_v_e != 114LL)) && (ache_v_e != 92LL)) && (ache_v_e != 34LL))) {
(void)(({ int64_t _a0 = ache_v_line; int64_t _a1 = ache_v_col; const char* _a2 = ache_concat(3, (const char*[]){"invalid escape sequence '\\", ache_u_esc(ache_chr(ache_v_e)), "'"}); ache_u_lex_error(_a0, _a1, _a2); }));
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(2LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(2LL)); ache_v_col = _v; _v; }));
}
else {
(void)((ache_v_i = ache_v_n));
}
}
else {
if ((ache_byte_at(ache_v_src, ache_v_i) == 34LL)) {
(void)((ache_v_closed = true));
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_col = _v; _v; }));
}
}
if ((!ache_v_closed)) {
(void)(ache_u_lex_error(ache_v_line, ache_v_scol, "unterminated string"));
}
(void)(({ const char* _a0 = "STRING"; int64_t _a1 = ache_v_line; int64_t _a2 = ache_v_scol; const char* _a3 = ache_slice(ache_v_src, ache_v_start, ache_v_i); ache_u_push_tok(_a0, _a1, _a2, _a3); }));
}
else {
int64_t ache_v_scol = ache_v_col; (void)ache_v_scol;
int64_t ache_v_d = 0LL; (void)ache_v_d;
if ((((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL))) < ache_v_n)) {
(void)((ache_v_d = ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL))))));
}
bool ache_v_matched = (((((((((((((((((((((ache_v_c == 61LL) && (ache_v_d == 61LL)) || ((ache_v_c == 33LL) && (ache_v_d == 61LL))) || ((ache_v_c == 60LL) && (ache_v_d == 61LL))) || ((ache_v_c == 62LL) && (ache_v_d == 61LL))) || ((ache_v_c == 38LL) && (ache_v_d == 38LL))) || ((ache_v_c == 124LL) && (ache_v_d == 124LL))) || ((ache_v_c == 45LL) && (ache_v_d == 62LL))) || ((ache_v_c == 61LL) && (ache_v_d == 62LL))) || ((ache_v_c == 63LL) && (ache_v_d == 46LL))) || ((ache_v_c == 46LL) && (ache_v_d == 46LL))) || ((ache_v_c == 43LL) && (ache_v_d == 61LL))) || ((ache_v_c == 45LL) && (ache_v_d == 61LL))) || ((ache_v_c == 42LL) && (ache_v_d == 61LL))) || ((ache_v_c == 47LL) && (ache_v_d == 61LL))) || ((ache_v_c == 37LL) && (ache_v_d == 61LL))) || ((ache_v_c == 38LL) && (ache_v_d == 61LL))) || ((ache_v_c == 124LL) && (ache_v_d == 61LL))) || ((ache_v_c == 94LL) && (ache_v_d == 61LL))) || ((ache_v_c == 60LL) && (ache_v_d == 60LL))) || ((ache_v_c == 62LL) && (ache_v_d == 62LL))); (void)ache_v_matched;
int64_t ache_v_e = 0LL; (void)ache_v_e;
if ((((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(2LL))) < ache_v_n)) {
(void)((ache_v_e = ache_byte_at(ache_v_src, ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(2LL))))));
}
if (((((ache_v_c == 60LL) || (ache_v_c == 62LL)) && (ache_v_d == ache_v_c)) && (ache_v_e == 61LL))) {
(void)(({ const char* _a0 = "OP"; int64_t _a1 = ache_v_line; int64_t _a2 = ache_v_scol; const char* _a3 = ache_slice(ache_v_src, ache_v_i, ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(3LL)))); ache_u_push_tok(_a0, _a1, _a2, _a3); }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(3LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(3LL)); ache_v_col = _v; _v; }));
}
else if (ache_v_matched) {
(void)(({ const char* _a0 = "OP"; int64_t _a1 = ache_v_line; int64_t _a2 = ache_v_scol; const char* _a3 = ache_slice(ache_v_src, ache_v_i, ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(2LL)))); ache_u_push_tok(_a0, _a1, _a2, _a3); }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(2LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(2LL)); ache_v_col = _v; _v; }));
}
else if (ache_u_is_single_op(ache_v_c)) {
(void)(({ const char* _a0 = "OP"; int64_t _a1 = ache_v_line; int64_t _a2 = ache_v_scol; const char* _a3 = ache_chr(ache_v_c); ache_u_push_tok(_a0, _a1, _a2, _a3); }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
(void)(({ int64_t _v = ache_v_col; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_col = _v; _v; }));
}
else {
(void)(({ int64_t _a0 = ache_v_line; int64_t _a1 = ache_v_scol; const char* _a2 = ache_concat(3, (const char*[]){"unexpected character '", ache_u_esc(ache_chr(ache_v_c)), "'"}); ache_u_lex_error(_a0, _a1, _a2); }));
}
}
}
(void)(ache_u_push_tok("EOF", ache_v_line, ache_v_col, ""));
}
const char* ache_u_cur_kind() {
return ((const char*)(uintptr_t)ache_arr_get(ache_v_tkind, ache_v_tp));
}
const char* ache_u_cur_text() {
return ((const char*)(uintptr_t)ache_arr_get(ache_v_ttext, ache_v_tp));
}
bool ache_u_is_op(__attribute__((unused)) const char* ache_v_op) {
return ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_tkind, ache_v_tp)), "OP") == 0) && ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ttext, ache_v_tp)); const char* _a1 = ache_v_op; (strcmp(_a0, _a1) == 0); }));
}
bool ache_u_is_kw(__attribute__((unused)) const char* ache_v_kw) {
return ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_tkind, ache_v_tp)), "KW") == 0) && ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ttext, ache_v_tp)); const char* _a1 = ache_v_kw; (strcmp(_a0, _a1) == 0); }));
}
void ache_u_die(__attribute__((unused)) const char* ache_v_what) {
(void)(({ const char* _ache_eprint_v = ({ const char* _a1 = ache_str(ache_arr_get(ache_v_tline, ache_v_tp)); const char* _a3 = ache_str(ache_arr_get(ache_v_tcol, ache_v_tp)); const char* _a5 = ache_v_what; const char* _a7 = ache_u_esc(((const char*)(uintptr_t)ache_arr_get(ache_v_ttext, ache_v_tp))); ache_concat(9, (const char*[]){"error ", _a1, ":", _a3, " expected ", _a5, ", got '", _a7, "'"}); }); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(1LL));
}
void ache_u_expect_op(__attribute__((unused)) const char* ache_v_op) {
if ((!ache_u_is_op(ache_v_op))) {
(void)(ache_u_die(ache_v_op));
}
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
}
const char* ache_u_expect_ident() {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_tkind, ache_v_tp)), "IDENT") != 0)) {
(void)(ache_u_die("identifier"));
}
const char* ache_v_name = ((const char*)(uintptr_t)ache_arr_get(ache_v_ttext, ache_v_tp)); (void)ache_v_name;
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
return ache_v_name;
}
int64_t ache_u_new_node(__attribute__((unused)) const char* ache_v_kind, __attribute__((unused)) const char* ache_v_text) {
(void)(ache_arr_push(ache_v_nkind, (int64_t)(uintptr_t)(ache_v_kind)));
(void)(ache_arr_push(ache_v_ntext, (int64_t)(uintptr_t)(ache_v_text)));
(void)(ache_arr_push(ache_v_nchild, (int64_t)(uintptr_t)(-1LL)));
(void)(ache_arr_push(ache_v_nnext, (int64_t)(uintptr_t)(-1LL)));
(void)(ache_arr_push(ache_v_nlast, (int64_t)(uintptr_t)(-1LL)));
(void)(ache_arr_push(ache_v_nflag, (int64_t)(uintptr_t)(0LL)));
int64_t ache_v_at = ache_v_tp; (void)ache_v_at;
if ((ache_v_tp > 1LL)) {
(void)((ache_v_at = ((int64_t)((uint64_t)(ache_v_tp) - (uint64_t)(1LL)))));
}
(void)(({ AcheArray* _a0 = ache_v_nline; int64_t _a1 = ache_arr_get(ache_v_tline, ache_v_at); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(({ AcheArray* _a0 = ache_v_ncol; int64_t _a1 = ache_arr_get(ache_v_tcol, ache_v_at); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
return ((int64_t)((uint64_t)((ache_v_nkind)->len) - (uint64_t)(1LL)));
}
void ache_u_add_child(__attribute__((unused)) int64_t ache_v_parent, __attribute__((unused)) int64_t ache_v_child) {
if ((ache_arr_get(ache_v_nchild, ache_v_parent) < 0LL)) {
(void)(({ AcheArray* _a = ache_v_nchild; int64_t _i = ache_v_parent; int64_t _v = (int64_t)(uintptr_t)(ache_v_child); ache_arr_set(_a, _i, _v); _v; }));
}
else {
(void)(({ AcheArray* _a = ache_v_nnext; int64_t _i = ache_arr_get(ache_v_nlast, ache_v_parent); int64_t _v = (int64_t)(uintptr_t)(ache_v_child); ache_arr_set(_a, _i, _v); _v; }));
}
(void)(({ AcheArray* _a = ache_v_nlast; int64_t _i = ache_v_parent; int64_t _v = (int64_t)(uintptr_t)(ache_v_child); ache_arr_set(_a, _i, _v); _v; }));
}
void ache_u_depth_enter() {
(void)(({ int64_t _v = ache_v_parse_depth; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_parse_depth = _v; _v; }));
if ((ache_v_parse_depth > 256LL)) {
(void)(({ const char* _ache_eprint_v = "error: nesting too deep"; fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(1LL));
}
}
int64_t ache_u_parse_primary() {
const char* ache_v_kind = ache_u_cur_kind(); (void)ache_v_kind;
const char* ache_v_text = ache_u_cur_text(); (void)ache_v_text;
if ((strcmp(ache_v_kind, "INT") == 0)) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
return ache_u_new_node("int", ache_v_text);
}
if ((strcmp(ache_v_kind, "FLOAT") == 0)) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
return ache_u_new_node("float", ache_v_text);
}
if ((strcmp(ache_v_kind, "STRING") == 0)) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
return ache_u_new_node("string", ache_v_text);
}
if ((strcmp(ache_v_kind, "IDENT") == 0)) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
return ache_u_new_node("ident", ache_v_text);
}
if ((ache_u_is_kw("true") || ache_u_is_kw("false"))) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
return ache_u_new_node("bool", ache_v_text);
}
if (ache_u_is_kw("nil")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
return ache_u_new_node("nil", ache_v_text);
}
if (ache_u_is_op("(")) {
(void)(ache_u_depth_enter());
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_e = ache_u_parse_expr(); (void)ache_v_e;
(void)(ache_u_expect_op(")"));
(void)(({ int64_t _v = ache_v_parse_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_parse_depth = _v; _v; }));
return ache_v_e;
}
if (ache_u_is_op("[")) {
(void)(ache_u_depth_enter());
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_arr = ache_u_new_node("array", ""); (void)ache_v_arr;
if ((!ache_u_is_op("]"))) {
(void)(({ int64_t _a0 = ache_v_arr; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
while (ache_u_is_op(",")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
(void)(({ int64_t _a0 = ache_v_arr; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
}
}
(void)(ache_u_expect_op("]"));
(void)(({ int64_t _v = ache_v_parse_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_parse_depth = _v; _v; }));
return ache_v_arr;
}
if (ache_u_is_kw("match")) {
(void)(ache_u_depth_enter());
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_node = ache_u_new_node("match", ""); (void)ache_v_node;
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
(void)(ache_u_expect_op("{"));
while ((!ache_u_is_op("}"))) {
int64_t ache_v_arm = ache_u_new_node("arm", ""); (void)ache_v_arm;
(void)(({ AcheArray* _a = ache_v_nline; int64_t _i = ache_v_arm; int64_t _v = (int64_t)(uintptr_t)(ache_arr_get(ache_v_tline, ache_v_tp)); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_ncol; int64_t _i = ache_v_arm; int64_t _v = (int64_t)(uintptr_t)(ache_arr_get(ache_v_tcol, ache_v_tp)); ache_arr_set(_a, _i, _v); _v; }));
if (ache_u_is_op("-")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_pat = ache_u_new_node("un", "-"); (void)ache_v_pat;
(void)(({ int64_t _a0 = ache_v_pat; int64_t _a1 = ache_u_parse_postfix(); ache_u_add_child(_a0, _a1); }));
(void)(ache_u_add_child(ache_v_arm, ache_v_pat));
}
else {
(void)(({ int64_t _a0 = ache_v_arm; int64_t _a1 = ache_u_parse_postfix(); ache_u_add_child(_a0, _a1); }));
}
(void)(ache_u_expect_op("=>"));
(void)(({ int64_t _a0 = ache_v_arm; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
(void)(ache_u_add_child(ache_v_node, ache_v_arm));
if (ache_u_is_op(",")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
}
}
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
(void)(({ int64_t _v = ache_v_parse_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_parse_depth = _v; _v; }));
return ache_v_node;
}
if (ache_u_is_op("|")) {
(void)(ache_u_depth_enter());
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_lam = ache_u_new_node("lambda", ""); (void)ache_v_lam;
if ((!ache_u_is_op("|"))) {
(void)(({ int64_t _a0 = ache_v_lam; int64_t _a1 = ache_u_new_node("param", ache_u_expect_ident()); ache_u_add_child(_a0, _a1); }));
while (ache_u_is_op(",")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
(void)(({ int64_t _a0 = ache_v_lam; int64_t _a1 = ache_u_new_node("param", ache_u_expect_ident()); ache_u_add_child(_a0, _a1); }));
}
}
(void)(ache_u_expect_op("|"));
(void)(({ int64_t _a0 = ache_v_lam; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
(void)(({ int64_t _v = ache_v_parse_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_parse_depth = _v; _v; }));
return ache_v_lam;
}
(void)(ache_u_die("expression"));
return -1LL;
}
int64_t ache_u_parse_postfix() {
int64_t ache_v_e = ache_u_parse_primary(); (void)ache_v_e;
bool ache_v_done = false; (void)ache_v_done;
while ((!ache_v_done)) {
if (ache_u_is_op("(")) {
(void)(ache_u_depth_enter());
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_call = ache_u_new_node("call", ""); (void)ache_v_call;
(void)(ache_u_add_child(ache_v_call, ache_v_e));
if ((!ache_u_is_op(")"))) {
(void)(({ int64_t _a0 = ache_v_call; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
while (ache_u_is_op(",")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
(void)(({ int64_t _a0 = ache_v_call; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
}
}
(void)(ache_u_expect_op(")"));
(void)(({ int64_t _v = ache_v_parse_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_parse_depth = _v; _v; }));
(void)((ache_v_e = ache_v_call));
}
else if ((ache_u_is_op(".") || ache_u_is_op("?."))) {
bool ache_v_opt = ache_u_is_op("?."); (void)ache_v_opt;
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
const char* ache_v_field = ache_u_expect_ident(); (void)ache_v_field;
int64_t ache_v_node = ache_u_new_node("field", ache_v_field); (void)ache_v_node;
if (ache_v_opt) {
int64_t ache_v_tr = ache_u_new_node("try", "?."); (void)ache_v_tr;
(void)(({ AcheArray* _a = ache_v_nline; int64_t _i = ache_v_tr; int64_t _v = (int64_t)(uintptr_t)(ache_arr_get(ache_v_tline, ((int64_t)((uint64_t)(ache_v_tp) - (uint64_t)(2LL))))); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_ncol; int64_t _i = ache_v_tr; int64_t _v = (int64_t)(uintptr_t)(ache_arr_get(ache_v_tcol, ((int64_t)((uint64_t)(ache_v_tp) - (uint64_t)(2LL))))); ache_arr_set(_a, _i, _v); _v; }));
(void)(ache_u_add_child(ache_v_tr, ache_v_e));
(void)((ache_v_e = ache_v_tr));
}
(void)(ache_u_add_child(ache_v_node, ache_v_e));
(void)((ache_v_e = ache_v_node));
}
else if (ache_u_is_op("[")) {
(void)(ache_u_depth_enter());
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_node = ache_u_new_node("index", ""); (void)ache_v_node;
(void)(ache_u_add_child(ache_v_node, ache_v_e));
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
(void)(ache_u_expect_op("]"));
(void)(({ int64_t _v = ache_v_parse_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_parse_depth = _v; _v; }));
(void)((ache_v_e = ache_v_node));
}
else if (ache_u_is_op("?")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_node = ache_u_new_node("try", "?"); (void)ache_v_node;
(void)(ache_u_add_child(ache_v_node, ache_v_e));
(void)((ache_v_e = ache_v_node));
}
else {
(void)((ache_v_done = true));
}
}
return ache_v_e;
}
int64_t ache_u_parse_unary() {
if (((ache_u_is_op("-") || ache_u_is_op("!")) || ache_u_is_op("~"))) {
(void)(ache_u_depth_enter());
const char* ache_v_op = ache_u_cur_text(); (void)ache_v_op;
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_node = ache_u_new_node("un", ache_v_op); (void)ache_v_node;
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_unary(); ache_u_add_child(_a0, _a1); }));
(void)(({ int64_t _v = ache_v_parse_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_parse_depth = _v; _v; }));
return ache_v_node;
}
return ache_u_parse_postfix();
}
bool ache_u_is_bin_op(__attribute__((unused)) int64_t ache_v_level, __attribute__((unused)) const char* ache_v_op) {
if ((ache_v_level == 0LL)) {
return (((strcmp(ache_v_op, "*") == 0) || (strcmp(ache_v_op, "/") == 0)) || (strcmp(ache_v_op, "%") == 0));
}
if ((ache_v_level == 1LL)) {
return ((strcmp(ache_v_op, "+") == 0) || (strcmp(ache_v_op, "-") == 0));
}
if ((ache_v_level == 2LL)) {
return ((strcmp(ache_v_op, "<<") == 0) || (strcmp(ache_v_op, ">>") == 0));
}
if ((ache_v_level == 3LL)) {
return (strcmp(ache_v_op, "..") == 0);
}
if ((ache_v_level == 4LL)) {
return ((((strcmp(ache_v_op, "<") == 0) || (strcmp(ache_v_op, ">") == 0)) || (strcmp(ache_v_op, "<=") == 0)) || (strcmp(ache_v_op, ">=") == 0));
}
if ((ache_v_level == 5LL)) {
return ((strcmp(ache_v_op, "==") == 0) || (strcmp(ache_v_op, "!=") == 0));
}
if ((ache_v_level == 6LL)) {
return (strcmp(ache_v_op, "&") == 0);
}
if ((ache_v_level == 7LL)) {
return (strcmp(ache_v_op, "^") == 0);
}
if ((ache_v_level == 8LL)) {
return (strcmp(ache_v_op, "|") == 0);
}
if ((ache_v_level == 9LL)) {
return (strcmp(ache_v_op, "&&") == 0);
}
return (strcmp(ache_v_op, "||") == 0);
}
int64_t ache_u_parse_level(__attribute__((unused)) int64_t ache_v_level) {
if ((ache_v_level < 0LL)) {
return ache_u_parse_unary();
}
int64_t ache_v_e = ache_u_parse_level(((int64_t)((uint64_t)(ache_v_level) - (uint64_t)(1LL)))); (void)ache_v_e;
while (((strcmp(ache_u_cur_kind(), "OP") == 0) && ({ int64_t _a0 = ache_v_level; const char* _a1 = ache_u_cur_text(); ache_u_is_bin_op(_a0, _a1); }))) {
const char* ache_v_op = ache_u_cur_text(); (void)ache_v_op;
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_node = ache_u_new_node("bin", ache_v_op); (void)ache_v_node;
(void)(ache_u_add_child(ache_v_node, ache_v_e));
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_level(((int64_t)((uint64_t)(ache_v_level) - (uint64_t)(1LL)))); ache_u_add_child(_a0, _a1); }));
(void)((ache_v_e = ache_v_node));
}
return ache_v_e;
}
int64_t ache_u_parse_expr() {
int64_t ache_v_e = ache_u_parse_level(10LL); (void)ache_v_e;
if (((((((((((ache_u_is_op("=") || ache_u_is_op("+=")) || ache_u_is_op("-=")) || ache_u_is_op("*=")) || ache_u_is_op("/=")) || ache_u_is_op("%=")) || ache_u_is_op("&=")) || ache_u_is_op("|=")) || ache_u_is_op("^=")) || ache_u_is_op("<<=")) || ache_u_is_op(">>="))) {
(void)(ache_u_depth_enter());
const char* ache_v_op = ache_u_cur_text(); (void)ache_v_op;
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_node = ache_u_new_node("bin", ache_v_op); (void)ache_v_node;
(void)(ache_u_add_child(ache_v_node, ache_v_e));
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
(void)(({ int64_t _v = ache_v_parse_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_parse_depth = _v; _v; }));
return ache_v_node;
}
return ache_v_e;
}
int64_t ache_u_parse_let() {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_mut_flag = 0LL; (void)ache_v_mut_flag;
if (ache_u_is_kw("mut")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
(void)((ache_v_mut_flag = 1LL));
}
const char* ache_v_name = ache_u_expect_ident(); (void)ache_v_name;
int64_t ache_v_node = ache_u_new_node("let", ache_v_name); (void)ache_v_node;
(void)(({ AcheArray* _a = ache_v_nflag; int64_t _i = ache_v_node; int64_t _v = (int64_t)(uintptr_t)(ache_v_mut_flag); ache_arr_set(_a, _i, _v); _v; }));
(void)(ache_u_expect_op("="));
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
if (ache_u_is_op(";")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
}
return ache_v_node;
}
int64_t ache_u_parse_stmt() {
if (ache_u_is_kw("let")) {
return ache_u_parse_let();
}
if (ache_u_is_kw("if")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_node = ache_u_new_node("if", ""); (void)ache_v_node;
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_block(); ache_u_add_child(_a0, _a1); }));
if (ache_u_is_kw("else")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
if (ache_u_is_kw("if")) {
(void)(ache_u_depth_enter());
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_stmt(); ache_u_add_child(_a0, _a1); }));
(void)(({ int64_t _v = ache_v_parse_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_parse_depth = _v; _v; }));
}
else {
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_block(); ache_u_add_child(_a0, _a1); }));
}
}
return ache_v_node;
}
if (ache_u_is_kw("while")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_node = ache_u_new_node("while", ""); (void)ache_v_node;
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_block(); ache_u_add_child(_a0, _a1); }));
return ache_v_node;
}
if (ache_u_is_kw("for")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
const char* ache_v_name = ache_u_expect_ident(); (void)ache_v_name;
if ((!ache_u_is_kw("in"))) {
(void)(ache_u_die("in"));
}
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_node = ache_u_new_node("for", ache_v_name); (void)ache_v_node;
(void)(({ AcheArray* _a = ache_v_nline; int64_t _i = ache_v_node; int64_t _v = (int64_t)(uintptr_t)(ache_arr_get(ache_v_tline, ((int64_t)((uint64_t)(ache_v_tp) - (uint64_t)(2LL))))); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_ncol; int64_t _i = ache_v_node; int64_t _v = (int64_t)(uintptr_t)(ache_arr_get(ache_v_tcol, ((int64_t)((uint64_t)(ache_v_tp) - (uint64_t)(2LL))))); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_block(); ache_u_add_child(_a0, _a1); }));
return ache_v_node;
}
if (ache_u_is_kw("break")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_node = ache_u_new_node("break", ""); (void)ache_v_node;
if (ache_u_is_op(";")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
}
return ache_v_node;
}
if (ache_u_is_kw("continue")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_node = ache_u_new_node("continue", ""); (void)ache_v_node;
if (ache_u_is_op(";")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
}
return ache_v_node;
}
if (ache_u_is_kw("return")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_node = ache_u_new_node("return", ""); (void)ache_v_node;
if (((!ache_u_is_op("}")) && (!ache_u_is_op(";")))) {
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
}
if (ache_u_is_op(";")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
}
return ache_v_node;
}
int64_t ache_v_node = ache_u_new_node("expr", ""); (void)ache_v_node;
(void)(({ AcheArray* _a = ache_v_nline; int64_t _i = ache_v_node; int64_t _v = (int64_t)(uintptr_t)(ache_arr_get(ache_v_tline, ache_v_tp)); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_ncol; int64_t _i = ache_v_node; int64_t _v = (int64_t)(uintptr_t)(ache_arr_get(ache_v_tcol, ache_v_tp)); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_expr(); ache_u_add_child(_a0, _a1); }));
if (ache_u_is_op(";")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
}
return ache_v_node;
}
int64_t ache_u_parse_block() {
(void)(ache_u_depth_enter());
(void)(ache_u_expect_op("{"));
int64_t ache_v_node = ache_u_new_node("block", ""); (void)ache_v_node;
while ((!ache_u_is_op("}"))) {
if ((strcmp(ache_u_cur_kind(), "EOF") == 0)) {
(void)(ache_u_die("}"));
}
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_stmt(); ache_u_add_child(_a0, _a1); }));
}
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
(void)(({ int64_t _v = ache_v_parse_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_parse_depth = _v; _v; }));
return ache_v_node;
}
int64_t ache_u_parse_program() {
int64_t ache_v_prog = ache_u_new_node("program", ""); (void)ache_v_prog;
while ((strcmp(ache_u_cur_kind(), "EOF") != 0)) {
if (ache_u_is_kw("use")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_node = ache_u_new_node("use", ""); (void)ache_v_node;
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_new_node("ident", ache_u_expect_ident()); ache_u_add_child(_a0, _a1); }));
while (ache_u_is_op(",")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_new_node("ident", ache_u_expect_ident()); ache_u_add_child(_a0, _a1); }));
}
if (ache_u_is_op(";")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
}
(void)(ache_u_add_child(ache_v_prog, ache_v_node));
}
else if (ache_u_is_kw("fn")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
const char* ache_v_name = ache_u_expect_ident(); (void)ache_v_name;
int64_t ache_v_node = ache_u_new_node("fn", ache_v_name); (void)ache_v_node;
(void)(ache_u_expect_op("("));
if ((!ache_u_is_op(")"))) {
bool ache_v_more = true; (void)ache_v_more;
while (ache_v_more) {
int64_t ache_v_param = ache_u_new_node("param", ache_u_expect_ident()); (void)ache_v_param;
if (ache_u_is_op(":")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
(void)(({ int64_t _a0 = ache_v_param; int64_t _a1 = ache_u_new_node("ident", ache_u_expect_ident()); ache_u_add_child(_a0, _a1); }));
}
(void)(ache_u_add_child(ache_v_node, ache_v_param));
if (ache_u_is_op(",")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
}
else {
(void)((ache_v_more = false));
}
}
}
(void)(ache_u_expect_op(")"));
if (ache_u_is_op("->")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
int64_t ache_v_ret = ache_u_new_node("param", "->"); (void)ache_v_ret;
(void)(({ int64_t _a0 = ache_v_ret; int64_t _a1 = ache_u_new_node("ident", ache_u_expect_ident()); ache_u_add_child(_a0, _a1); }));
(void)(ache_u_add_child(ache_v_node, ache_v_ret));
}
(void)(({ int64_t _a0 = ache_v_node; int64_t _a1 = ache_u_parse_block(); ache_u_add_child(_a0, _a1); }));
(void)(ache_u_add_child(ache_v_prog, ache_v_node));
}
else if (ache_u_is_kw("struct")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
const char* ache_v_name = ache_u_expect_ident(); (void)ache_v_name;
int64_t ache_v_node = ache_u_new_node("struct", ache_v_name); (void)ache_v_node;
(void)(ache_u_expect_op("{"));
while ((!ache_u_is_op("}"))) {
int64_t ache_v_field = ache_u_new_node("param", ache_u_expect_ident()); (void)ache_v_field;
(void)(ache_u_expect_op(":"));
(void)(({ int64_t _a0 = ache_v_field; int64_t _a1 = ache_u_new_node("ident", ache_u_expect_ident()); ache_u_add_child(_a0, _a1); }));
(void)(ache_u_add_child(ache_v_node, ache_v_field));
if (ache_u_is_op(",")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
}
}
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
(void)(ache_u_add_child(ache_v_prog, ache_v_node));
}
else if (ache_u_is_kw("enum")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
const char* ache_v_name = ache_u_expect_ident(); (void)ache_v_name;
int64_t ache_v_node = ache_u_new_node("enum", ache_v_name); (void)ache_v_node;
(void)(ache_u_expect_op("{"));
while ((!ache_u_is_op("}"))) {
int64_t ache_v_variant = ache_u_new_node("param", ache_u_expect_ident()); (void)ache_v_variant;
if (ache_u_is_op("(")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
(void)(({ int64_t _a0 = ache_v_variant; int64_t _a1 = ache_u_new_node("ident", ache_u_expect_ident()); ache_u_add_child(_a0, _a1); }));
(void)(ache_u_expect_op(")"));
}
(void)(ache_u_add_child(ache_v_node, ache_v_variant));
if (ache_u_is_op(",")) {
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
}
}
(void)(({ int64_t _v = ache_v_tp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tp = _v; _v; }));
(void)(ache_u_add_child(ache_v_prog, ache_v_node));
}
else if (ache_u_is_kw("let")) {
(void)(({ int64_t _a0 = ache_v_prog; int64_t _a1 = ache_u_parse_let(); ache_u_add_child(_a0, _a1); }));
}
else {
(void)(ache_u_die("use, fn, struct, enum or let"));
}
}
return ache_v_prog;
}
int64_t ache_u_global_find(__attribute__((unused)) const char* ache_v_name) {
if (ache_map_has(ache_v_g_idx, ache_v_name)) {
return ache_map_get(ache_v_g_idx, ache_v_name);
}
return 0LL;
}
int64_t ache_u_global_lookup(__attribute__((unused)) const char* ache_v_name) {
int64_t ache_v_gi = ache_u_global_find(ache_v_name); (void)ache_v_gi;
if (((ache_v_gi > 0LL) && (ache_v_gi <= ache_v_globals_visible))) {
return ache_v_gi;
}
return 0LL;
}
int64_t ache_u_fn_find(__attribute__((unused)) const char* ache_v_name) {
if (ache_map_has(ache_v_fn_idx, ache_v_name)) {
return ache_map_get(ache_v_fn_idx, ache_v_name);
}
return 0LL;
}
int64_t ache_u_st_find(__attribute__((unused)) const char* ache_v_name) {
if (ache_map_has(ache_v_st_idx, ache_v_name)) {
return ache_map_get(ache_v_st_idx, ache_v_name);
}
return 0LL;
}
int64_t ache_u_fld_find(__attribute__((unused)) const char* ache_v_owner, __attribute__((unused)) const char* ache_v_name) {
const char* ache_v_key = ache_concat(3, (const char*[]){ache_v_owner, ".", ache_v_name}); (void)ache_v_key;
if (ache_map_has(ache_v_fld_idx, ache_v_key)) {
return ache_map_get(ache_v_fld_idx, ache_v_key);
}
return 0LL;
}
int64_t ache_u_var_find(__attribute__((unused)) const char* ache_v_owner, __attribute__((unused)) const char* ache_v_name) {
const char* ache_v_key = ache_concat(3, (const char*[]){ache_v_owner, ".", ache_v_name}); (void)ache_v_key;
if (ache_map_has(ache_v_var_idx, ache_v_key)) {
return ache_map_get(ache_v_var_idx, ache_v_key);
}
return 0LL;
}
void ache_u_check_die(__attribute__((unused)) const char* ache_v_msg, __attribute__((unused)) const char* ache_v_name) {
if (((ache_v_check_node >= 0LL) && (ache_arr_get(ache_v_nline, ache_v_check_node) != 0LL))) {
(void)(({ const char* _ache_eprint_v = ({ const char* _a1 = ache_str(ache_arr_get(ache_v_nline, ache_v_check_node)); const char* _a3 = ache_str(ache_arr_get(ache_v_ncol, ache_v_check_node)); const char* _a5 = ache_v_msg; const char* _a7 = ache_u_esc(ache_v_name); ache_concat(9, (const char*[]){"error ", _a1, ":", _a3, ": ", _a5, " '", _a7, "'"}); }); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
}
else {
(void)(({ const char* _ache_eprint_v = ({ const char* _a1 = ache_v_msg; const char* _a3 = ache_u_esc(ache_v_name); ache_concat(5, (const char*[]){"error: ", _a1, " '", _a3, "'"}); }); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
}
(void)(ache_exit(1LL));
}
int64_t ache_u_local_find(__attribute__((unused)) const char* ache_v_name) {
if (ache_map_has(ache_v_sym_idx, ache_v_name)) {
return ache_map_get(ache_v_sym_idx, ache_v_name);
}
return 0LL;
}
void ache_u_infer_gen_bump() {
(void)(({ int64_t _v = ache_v_infer_epoch; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_infer_epoch = _v; _v; }));
(void)(({ int64_t _v = ache_v_infer_gen_counter; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_infer_gen_counter = _v; _v; }));
(void)((ache_v_infer_gen = ache_v_infer_gen_counter));
}
void ache_u_locals_truncate(__attribute__((unused)) int64_t ache_v_saved) {
if ((ache_v_nsyms > ache_v_saved)) {
if (({ int64_t _a0 = ache_arr_get(ache_v_sym_saved_epoch, ((int64_t)((uint64_t)(ache_v_saved) + (uint64_t)(1LL)))); int64_t _a1 = ache_v_infer_epoch; (_a0 == _a1); })) {
(void)((ache_v_infer_gen = ache_arr_get(ache_v_sym_saved_gen, ((int64_t)((uint64_t)(ache_v_saved) + (uint64_t)(1LL))))));
}
else {
(void)(({ int64_t _v = ache_v_infer_gen_counter; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_infer_gen_counter = _v; _v; }));
(void)((ache_v_infer_gen = ache_v_infer_gen_counter));
}
}
while ((ache_v_nsyms > ache_v_saved)) {
(void)(({ AcheMap* _a0 = ache_v_sym_idx; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_sym_name, ache_v_nsyms)); int64_t _a2 = ache_arr_get(ache_v_sym_prev, ache_v_nsyms); ache_map_set(_a0, _a1, _a2); }));
(void)(({ int64_t _v = ache_v_nsyms; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_nsyms = _v; _v; }));
}
}
void ache_u_sym_add(__attribute__((unused)) const char* ache_v_name, __attribute__((unused)) int64_t ache_v_ty, __attribute__((unused)) const char* ache_v_tname, __attribute__((unused)) int64_t ache_v_mut_flag) {
int64_t ache_v_saved_gen = ache_v_infer_gen; (void)ache_v_saved_gen;
int64_t ache_v_saved_epoch = ache_v_infer_epoch; (void)ache_v_saved_epoch;
(void)(({ int64_t _v = ache_v_infer_gen_counter; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_infer_gen_counter = _v; _v; }));
(void)((ache_v_infer_gen = ache_v_infer_gen_counter));
int64_t ache_v_prev = ache_u_local_find(ache_v_name); (void)ache_v_prev;
(void)(({ int64_t _v = ache_v_nsyms; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_nsyms = _v; _v; }));
if (({ int64_t _a0 = ache_v_nsyms; int64_t _a1 = (ache_v_sym_name)->len; (_a0 == _a1); })) {
(void)(ache_arr_push(ache_v_sym_name, (int64_t)(uintptr_t)(ache_v_name)));
(void)(ache_arr_push(ache_v_sym_ty, (int64_t)(uintptr_t)(ache_v_ty)));
(void)(ache_arr_push(ache_v_sym_tname, (int64_t)(uintptr_t)(ache_v_tname)));
(void)(ache_arr_push(ache_v_sym_mut, (int64_t)(uintptr_t)(ache_v_mut_flag)));
(void)(ache_arr_push(ache_v_sym_prev, (int64_t)(uintptr_t)(ache_v_prev)));
(void)(ache_arr_push(ache_v_sym_saved_gen, (int64_t)(uintptr_t)(ache_v_saved_gen)));
(void)(ache_arr_push(ache_v_sym_saved_epoch, (int64_t)(uintptr_t)(ache_v_saved_epoch)));
}
else {
(void)(({ AcheArray* _a = ache_v_sym_name; int64_t _i = ache_v_nsyms; int64_t _v = (int64_t)(uintptr_t)(ache_v_name); ache_arr_set(_a, _i, _v); (const char*)(uintptr_t)_v; }));
(void)(({ AcheArray* _a = ache_v_sym_ty; int64_t _i = ache_v_nsyms; int64_t _v = (int64_t)(uintptr_t)(ache_v_ty); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_sym_tname; int64_t _i = ache_v_nsyms; int64_t _v = (int64_t)(uintptr_t)(ache_v_tname); ache_arr_set(_a, _i, _v); (const char*)(uintptr_t)_v; }));
(void)(({ AcheArray* _a = ache_v_sym_mut; int64_t _i = ache_v_nsyms; int64_t _v = (int64_t)(uintptr_t)(ache_v_mut_flag); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_sym_prev; int64_t _i = ache_v_nsyms; int64_t _v = (int64_t)(uintptr_t)(ache_v_prev); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_sym_saved_gen; int64_t _i = ache_v_nsyms; int64_t _v = (int64_t)(uintptr_t)(ache_v_saved_gen); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_sym_saved_epoch; int64_t _i = ache_v_nsyms; int64_t _v = (int64_t)(uintptr_t)(ache_v_saved_epoch); ache_arr_set(_a, _i, _v); _v; }));
}
(void)(ache_map_set(ache_v_sym_idx, ache_v_name, ache_v_nsyms));
}
int64_t ache_u_sym_find_ty(__attribute__((unused)) const char* ache_v_name) {
int64_t ache_v_li = ache_u_local_find(ache_v_name); (void)ache_v_li;
if ((ache_v_li > 0LL)) {
return ache_arr_get(ache_v_sym_ty, ache_v_li);
}
int64_t ache_v_gi = ache_u_global_lookup(ache_v_name); (void)ache_v_gi;
if ((ache_v_gi > 0LL)) {
return ache_arr_get(ache_v_g_ty, ache_v_gi);
}
return 5LL;
}
int64_t ache_u_lookup_mutable(__attribute__((unused)) const char* ache_v_name) {
int64_t ache_v_li = ache_u_local_find(ache_v_name); (void)ache_v_li;
if ((ache_v_li > 0LL)) {
return ache_arr_get(ache_v_sym_mut, ache_v_li);
}
int64_t ache_v_gi = ache_u_global_lookup(ache_v_name); (void)ache_v_gi;
if ((ache_v_gi > 0LL)) {
return ache_arr_get(ache_v_g_mut, ache_v_gi);
}
return -1LL;
}
bool ache_u_expr_aliases_immutable(__attribute__((unused)) int64_t ache_v_idx, __attribute__((unused)) const char* ache_v_shadow) {
const char* ache_v_kind = ((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_idx)); (void)ache_v_kind;
if ((strcmp(ache_v_kind, "ident") == 0)) {
if (({ const char* _a0 = ache_v_shadow; const char* _a1 = ache_concat(3, (const char*[]){" ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)), " "}); ache_contains(_a0, _a1); })) {
return false;
}
int64_t ache_v_t = ache_u_infer(ache_v_idx); (void)ache_v_t;
return ((((ache_v_t == 6LL) || (ache_v_t == 9LL)) || (ache_v_t == 8LL)) && (ache_u_lookup_mutable(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))) == 0LL));
}
if ((strcmp(ache_v_kind, "match") == 0)) {
int64_t ache_v_arm = ({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_idx); ache_arr_get(_a0, _a1); }); (void)ache_v_arm;
while ((ache_v_arm >= 0LL)) {
int64_t ache_v_pat = ache_arr_get(ache_v_nchild, ache_v_arm); (void)ache_v_pat;
int64_t ache_v_body = ache_arr_get(ache_v_nnext, ache_v_pat); (void)ache_v_body;
const char* ache_v_sh = ache_v_shadow; (void)ache_v_sh;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "call") == 0)) {
int64_t ache_v_bind = ({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_pat); ache_arr_get(_a0, _a1); }); (void)ache_v_bind;
if ((((ache_v_bind >= 0LL) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_bind)), "ident") == 0)) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind)), "_") != 0))) {
(void)((ache_v_sh = ({ const char* _a0 = ache_v_shadow; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind)); ache_concat(3, (const char*[]){_a0, _a1, " "}); })));
}
}
if (ache_u_expr_aliases_immutable(ache_v_body, ache_v_sh)) {
return true;
}
(void)((ache_v_arm = ache_arr_get(ache_v_nnext, ache_v_arm)));
}
return false;
}
if (((strcmp(ache_v_kind, "bin") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)), "=") == 0))) {
return ({ int64_t _a0 = ({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_idx); ache_arr_get(_a0, _a1); }); const char* _a1 = ache_v_shadow; ache_u_expr_aliases_immutable(_a0, _a1); });
}
return false;
}
int64_t ache_u_struct_arity(__attribute__((unused)) const char* ache_v_name) {
int64_t ache_v_i = ache_u_st_find(ache_v_name); (void)ache_v_i;
if ((ache_v_i > 0LL)) {
return ache_arr_get(ache_v_st_arity, ache_v_i);
}
return -1LL;
}
bool ache_u_is_struct(__attribute__((unused)) const char* ache_v_name) {
return (ache_u_struct_arity(ache_v_name) >= 0LL);
}
bool ache_u_is_enum(__attribute__((unused)) const char* ache_v_name) {
return (ache_u_struct_arity(ache_v_name) == -2LL);
}
int64_t ache_u_variant_tag(__attribute__((unused)) const char* ache_v_owner, __attribute__((unused)) const char* ache_v_name) {
int64_t ache_v_i = ache_u_var_find(ache_v_owner, ache_v_name); (void)ache_v_i;
if ((ache_v_i > 0LL)) {
return ache_arr_get(ache_v_var_tag, ache_v_i);
}
return -1LL;
}
int64_t ache_u_variant_payload(__attribute__((unused)) const char* ache_v_owner, __attribute__((unused)) const char* ache_v_name) {
int64_t ache_v_i = ache_u_var_find(ache_v_owner, ache_v_name); (void)ache_v_i;
if ((ache_v_i > 0LL)) {
return ache_arr_get(ache_v_var_ty, ache_v_i);
}
return 5LL;
}
int64_t ache_u_type_of_name(__attribute__((unused)) const char* ache_v_name) {
if ((strcmp(ache_v_name, "int") == 0)) {
return 0LL;
}
if ((strcmp(ache_v_name, "float") == 0)) {
return 1LL;
}
if ((strcmp(ache_v_name, "bool") == 0)) {
return 2LL;
}
if ((strcmp(ache_v_name, "string") == 0)) {
return 3LL;
}
if (ache_u_is_struct(ache_v_name)) {
return 7LL;
}
if (ache_u_is_enum(ache_v_name)) {
return 10LL;
}
return 5LL;
}
int64_t ache_u_child_at(__attribute__((unused)) int64_t ache_v_idx, __attribute__((unused)) int64_t ache_v_k) {
int64_t ache_v_c = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_c;
int64_t ache_v_i = ache_v_k; (void)ache_v_i;
while (((ache_v_c >= 0LL) && (ache_v_i > 0LL))) {
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
return ache_v_c;
}
int64_t ache_u_builtin_ret(__attribute__((unused)) const char* ache_v_name) {
if ((((((((((((((((((((((strcmp(ache_v_name, "len") == 0) || (strcmp(ache_v_name, "arg_count") == 0)) || (strcmp(ache_v_name, "byte_at") == 0)) || (strcmp(ache_v_name, "pid") == 0)) || (strcmp(ache_v_name, "map_len") == 0)) || (strcmp(ache_v_name, "map_get") == 0)) || (strcmp(ache_v_name, "map_get_or") == 0)) || (strcmp(ache_v_name, "parse_int") == 0)) || (strcmp(ache_v_name, "parse_int_or") == 0)) || (strcmp(ache_v_name, "now_ms") == 0)) || (strcmp(ache_v_name, "monotonic_ms") == 0)) || (strcmp(ache_v_name, "file_size") == 0)) || (strcmp(ache_v_name, "index_of") == 0)) || (strcmp(ache_v_name, "last_index_of") == 0)) || (strcmp(ache_v_name, "index_of_from") == 0)) || (strcmp(ache_v_name, "count") == 0)) || (strcmp(ache_v_name, "to_int") == 0)) || (strcmp(ache_v_name, "gcd") == 0)) || (strcmp(ache_v_name, "lcm") == 0)) || (strcmp(ache_v_name, "pow_int") == 0)) || (strcmp(ache_v_name, "signum") == 0))) {
return 0LL;
}
if (((((((((((((((((((((((((((((((((((((((((strcmp(ache_v_name, "read_file") == 0) || (strcmp(ache_v_name, "arg") == 0)) || (strcmp(ache_v_name, "slice") == 0)) || (strcmp(ache_v_name, "chr") == 0)) || (strcmp(ache_v_name, "str") == 0)) || (strcmp(ache_v_name, "join") == 0)) || (strcmp(ache_v_name, "trim") == 0)) || (strcmp(ache_v_name, "trim_start") == 0)) || (strcmp(ache_v_name, "trim_end") == 0)) || (strcmp(ache_v_name, "trim_chars") == 0)) || (strcmp(ache_v_name, "pad_left") == 0)) || (strcmp(ache_v_name, "pad_right") == 0)) || (strcmp(ache_v_name, "upper") == 0)) || (strcmp(ache_v_name, "strip_prefix") == 0)) || (strcmp(ache_v_name, "strip_suffix") == 0)) || (strcmp(ache_v_name, "lower") == 0)) || (strcmp(ache_v_name, "replace") == 0)) || (strcmp(ache_v_name, "repeat") == 0)) || (strcmp(ache_v_name, "str_float") == 0)) || (strcmp(ache_v_name, "env_get") == 0)) || (strcmp(ache_v_name, "cwd") == 0)) || (strcmp(ache_v_name, "trim") == 0)) || (strcmp(ache_v_name, "trim_chars") == 0)) || (strcmp(ache_v_name, "pad_left") == 0)) || (strcmp(ache_v_name, "pad_right") == 0)) || (strcmp(ache_v_name, "upper") == 0)) || (strcmp(ache_v_name, "lower") == 0)) || (strcmp(ache_v_name, "capitalize") == 0)) || (strcmp(ache_v_name, "replace") == 0)) || (strcmp(ache_v_name, "repeat") == 0)) || (strcmp(ache_v_name, "str_float") == 0)) || (strcmp(ache_v_name, "env_get") == 0)) || (strcmp(ache_v_name, "read_line") == 0)) || (strcmp(ache_v_name, "read_stdin") == 0)) || (strcmp(ache_v_name, "path_join") == 0)) || (strcmp(ache_v_name, "path_dir") == 0)) || (strcmp(ache_v_name, "path_base") == 0)) || (strcmp(ache_v_name, "path_ext") == 0)) || (strcmp(ache_v_name, "path_stem") == 0)) || (strcmp(ache_v_name, "from_bytes") == 0))) {
return 3LL;
}
if ((((strcmp(ache_v_name, "to_bytes") == 0) || (strcmp(ache_v_name, "map_values") == 0)) || (strcmp(ache_v_name, "read_bytes") == 0))) {
return 6LL;
}
if (((((((((strcmp(ache_v_name, "parse_float") == 0) || (strcmp(ache_v_name, "parse_float_or") == 0)) || (strcmp(ache_v_name, "floor") == 0)) || (strcmp(ache_v_name, "ceil") == 0)) || (strcmp(ache_v_name, "sqrt") == 0)) || (strcmp(ache_v_name, "to_float") == 0)) || (strcmp(ache_v_name, "round") == 0)) || (strcmp(ache_v_name, "trunc") == 0))) {
return 1LL;
}
if (((((((((((((((((((((((((((((((((((((strcmp(ache_v_name, "write_file") == 0) || (strcmp(ache_v_name, "map_has") == 0)) || (strcmp(ache_v_name, "map_remove") == 0)) || (strcmp(ache_v_name, "contains") == 0)) || (strcmp(ache_v_name, "starts_with") == 0)) || (strcmp(ache_v_name, "ends_with") == 0)) || (strcmp(ache_v_name, "env_has") == 0)) || (strcmp(ache_v_name, "env_set") == 0)) || (strcmp(ache_v_name, "env_unset") == 0)) || (strcmp(ache_v_name, "chdir") == 0)) || (strcmp(ache_v_name, "append_file") == 0)) || (strcmp(ache_v_name, "write_bytes") == 0)) || (strcmp(ache_v_name, "make_executable") == 0)) || (strcmp(ache_v_name, "file_exists") == 0)) || (strcmp(ache_v_name, "is_dir") == 0)) || (strcmp(ache_v_name, "is_file") == 0)) || (strcmp(ache_v_name, "mkdir") == 0)) || (strcmp(ache_v_name, "file_readable") == 0)) || (strcmp(ache_v_name, "mkdir_all") == 0)) || (strcmp(ache_v_name, "remove_file") == 0)) || (strcmp(ache_v_name, "rename_file") == 0)) || (strcmp(ache_v_name, "copy_file") == 0)) || (strcmp(ache_v_name, "is_digit") == 0)) || (strcmp(ache_v_name, "remove_dir") == 0)) || (strcmp(ache_v_name, "is_alpha") == 0)) || (strcmp(ache_v_name, "is_space") == 0)) || (strcmp(ache_v_name, "is_upper") == 0)) || (strcmp(ache_v_name, "is_lower") == 0)) || (strcmp(ache_v_name, "is_hex_digit") == 0)) || (strcmp(ache_v_name, "is_nan") == 0)) || (strcmp(ache_v_name, "is_inf") == 0)) || (strcmp(ache_v_name, "is_finite") == 0)) || (strcmp(ache_v_name, "is_alnum") == 0)) || (strcmp(ache_v_name, "is_nan") == 0)) || (strcmp(ache_v_name, "is_inf") == 0)) || (strcmp(ache_v_name, "is_finite") == 0))) {
return 2LL;
}
if ((((((((((((((strcmp(ache_v_name, "print") == 0) || (strcmp(ache_v_name, "eprint") == 0)) || (strcmp(ache_v_name, "exit") == 0)) || (strcmp(ache_v_name, "map_set") == 0)) || (strcmp(ache_v_name, "push") == 0)) || (strcmp(ache_v_name, "insert") == 0)) || (strcmp(ache_v_name, "clear") == 0)) || (strcmp(ache_v_name, "truncate") == 0)) || (strcmp(ache_v_name, "swap") == 0)) || (strcmp(ache_v_name, "sort") == 0)) || (strcmp(ache_v_name, "sleep_ms") == 0)) || (strcmp(ache_v_name, "sort_strings") == 0)) || (strcmp(ache_v_name, "reverse") == 0))) {
return 4LL;
}
if ((strcmp(ache_v_name, "map_new") == 0)) {
return 8LL;
}
if ((((((((strcmp(ache_v_name, "split") == 0) || (strcmp(ache_v_name, "map_keys") == 0)) || (strcmp(ache_v_name, "fields") == 0)) || (strcmp(ache_v_name, "lines") == 0)) || (strcmp(ache_v_name, "list_dir") == 0)) || (strcmp(ache_v_name, "split_once") == 0)) || (strcmp(ache_v_name, "rsplit_once") == 0))) {
return 9LL;
}
return -1LL;
}
int64_t ache_u_infer(__attribute__((unused)) int64_t ache_v_idx) {
if ((ache_v_idx < 0LL)) {
return ache_u_infer_compute(ache_v_idx);
}
while (({ int64_t _a0 = (ache_v_node_ty_gen)->len; int64_t _a1 = (ache_v_nkind)->len; (_a0 < _a1); })) {
(void)(ache_arr_push(ache_v_node_ty_cache, (int64_t)(uintptr_t)(0LL)));
(void)(ache_arr_push(ache_v_node_ty_gen, (int64_t)(uintptr_t)(0LL)));
}
if (({ int64_t _a0 = ache_arr_get(ache_v_node_ty_gen, ache_v_idx); int64_t _a1 = ache_v_infer_gen; (_a0 == _a1); })) {
return ache_arr_get(ache_v_node_ty_cache, ache_v_idx);
}
int64_t ache_v_t = ache_u_infer_compute(ache_v_idx); (void)ache_v_t;
(void)(({ AcheArray* _a = ache_v_node_ty_cache; int64_t _i = ache_v_idx; int64_t _v = (int64_t)(uintptr_t)(ache_v_t); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_node_ty_gen; int64_t _i = ache_v_idx; int64_t _v = (int64_t)(uintptr_t)(ache_v_infer_gen); ache_arr_set(_a, _i, _v); _v; }));
return ache_v_t;
}
int64_t ache_u_infer_compute(__attribute__((unused)) int64_t ache_v_idx) {
const char* ache_v_kind = ((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_idx)); (void)ache_v_kind;
if ((strcmp(ache_v_kind, "int") == 0)) {
return 0LL;
}
if ((strcmp(ache_v_kind, "float") == 0)) {
return 1LL;
}
if ((strcmp(ache_v_kind, "string") == 0)) {
return 3LL;
}
if ((strcmp(ache_v_kind, "bool") == 0)) {
return 2LL;
}
if ((strcmp(ache_v_kind, "nil") == 0)) {
return 11LL;
}
if ((strcmp(ache_v_kind, "ident") == 0)) {
return ache_u_sym_find_ty(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)));
}
if ((strcmp(ache_v_kind, "un") == 0)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)), "!") == 0)) {
return 2LL;
}
return ache_u_infer(ache_arr_get(ache_v_nchild, ache_v_idx));
}
if ((strcmp(ache_v_kind, "bin") == 0)) {
const char* ache_v_op = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)); (void)ache_v_op;
if (((((((((strcmp(ache_v_op, "==") == 0) || (strcmp(ache_v_op, "!=") == 0)) || (strcmp(ache_v_op, "&&") == 0)) || (strcmp(ache_v_op, "||") == 0)) || (strcmp(ache_v_op, "<=") == 0)) || (strcmp(ache_v_op, ">=") == 0)) || (strcmp(ache_v_op, "<") == 0)) || (strcmp(ache_v_op, ">") == 0))) {
return 2LL;
}
int64_t ache_v_a = ache_u_infer(ache_arr_get(ache_v_nchild, ache_v_idx)); (void)ache_v_a;
int64_t ache_v_b = ache_u_infer(({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_idx); ache_arr_get(_a0, _a1); })); (void)ache_v_b;
if ((((((((((((strcmp(ache_v_op, "=") == 0) || (strcmp(ache_v_op, "+=") == 0)) || (strcmp(ache_v_op, "-=") == 0)) || (strcmp(ache_v_op, "*=") == 0)) || (strcmp(ache_v_op, "/=") == 0)) || (strcmp(ache_v_op, "%=") == 0)) || (strcmp(ache_v_op, "&=") == 0)) || (strcmp(ache_v_op, "|=") == 0)) || (strcmp(ache_v_op, "^=") == 0)) || (strcmp(ache_v_op, "<<=") == 0)) || (strcmp(ache_v_op, ">>=") == 0))) {
return ache_v_a;
}
if (((strcmp(ache_v_op, "+") == 0) && ((ache_v_a == 3LL) || (ache_v_b == 3LL)))) {
return 3LL;
}
if (((((((strcmp(ache_v_op, "<<") == 0) || (strcmp(ache_v_op, ">>") == 0)) || (strcmp(ache_v_op, "&") == 0)) || (strcmp(ache_v_op, "|") == 0)) || (strcmp(ache_v_op, "^") == 0)) || (strcmp(ache_v_op, "%") == 0))) {
return 0LL;
}
if (((ache_v_a == 1LL) || (ache_v_b == 1LL))) {
return 1LL;
}
return 0LL;
}
if ((strcmp(ache_v_kind, "array") == 0)) {
if (((ache_arr_get(ache_v_nchild, ache_v_idx) >= 0LL) && (ache_u_infer(ache_arr_get(ache_v_nchild, ache_v_idx)) == 3LL))) {
return 9LL;
}
return 6LL;
}
if ((strcmp(ache_v_kind, "match") == 0)) {
int64_t ache_v_arm = ({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_idx); ache_arr_get(_a0, _a1); }); (void)ache_v_arm;
if ((ache_v_arm < 0LL)) {
return 5LL;
}
int64_t ache_v_pat = ache_arr_get(ache_v_nchild, ache_v_arm); (void)ache_v_pat;
int64_t ache_v_body = ache_arr_get(ache_v_nnext, ache_v_pat); (void)ache_v_body;
bool ache_v_bound = false; (void)ache_v_bound;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "call") == 0)) {
int64_t ache_v_pf = ache_arr_get(ache_v_nchild, ache_v_pat); (void)ache_v_pf;
int64_t ache_v_bind = ache_arr_get(ache_v_nnext, ache_v_pf); (void)ache_v_bind;
if (((((ache_v_bind >= 0LL) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_bind)), "ident") == 0)) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind)), "_") != 0)) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pf)), "field") == 0))) {
(void)(({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind)); int64_t _a1 = ({ const char* _a0 = ((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_pf); ache_arr_get(_a0, _a1); })); const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pf)); ache_u_variant_payload(_a0, _a1); }); const char* _a2 = ""; int64_t _a3 = 0LL; ache_u_sym_add(_a0, _a1, _a2, _a3); }));
(void)((ache_v_bound = true));
}
}
int64_t ache_v_t = ache_u_infer(ache_v_body); (void)ache_v_t;
if (ache_v_bound) {
(void)(ache_u_locals_truncate(((int64_t)((uint64_t)(ache_v_nsyms) - (uint64_t)(1LL)))));
}
return ache_v_t;
}
if ((strcmp(ache_v_kind, "field") == 0)) {
int64_t ache_v_base = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_base;
if ((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "ident") == 0) && ache_u_is_enum(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base)))) && (ache_u_lookup_mutable(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base))) < 0LL))) {
return 10LL;
}
const char* ache_v_sn = ache_u_expr_type_name(ache_v_base); (void)ache_v_sn;
int64_t ache_v_fi = 0LL; (void)ache_v_fi;
if ((strcmp(ache_v_sn, "") == 0)) {
if (({ AcheMap* _a0 = ache_v_fld_name_idx; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)); ache_map_has(_a0, _a1); })) {
(void)((ache_v_fi = ({ AcheMap* _a0 = ache_v_fld_name_idx; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)); ache_map_get(_a0, _a1); })));
}
}
else {
(void)((ache_v_fi = ({ const char* _a0 = ache_v_sn; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)); ache_u_fld_find(_a0, _a1); })));
}
if ((ache_v_fi > 0LL)) {
return ache_arr_get(ache_v_fld_ty, ache_v_fi);
}
return 0LL;
}
if ((strcmp(ache_v_kind, "index") == 0)) {
if ((ache_u_infer(ache_arr_get(ache_v_nchild, ache_v_idx)) == 9LL)) {
return 3LL;
}
return 0LL;
}
if ((strcmp(ache_v_kind, "call") == 0)) {
int64_t ache_v_f = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_f;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_f)), "ident") == 0)) {
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)), "copy") == 0) && (ache_arr_get(ache_v_nnext, ache_v_f) >= 0LL))) {
return ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_f));
}
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)), "slice") == 0) && (ache_arr_get(ache_v_nnext, ache_v_f) >= 0LL))) {
int64_t ache_v_st = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_f)); (void)ache_v_st;
if (((ache_v_st == 6LL) || (ache_v_st == 9LL))) {
return ache_v_st;
}
return 3LL;
}
if ((((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)), "abs") == 0) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)), "min") == 0)) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)), "max") == 0)) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)), "clamp") == 0)) && (ache_arr_get(ache_v_nnext, ache_v_f) >= 0LL))) {
return ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_f));
}
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)), "pop") == 0) && (ache_arr_get(ache_v_nnext, ache_v_f) >= 0LL))) {
if ((ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_f)) == 9LL)) {
return 3LL;
}
return 0LL;
}
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)), "remove_at") == 0) && (ache_arr_get(ache_v_nnext, ache_v_f) >= 0LL))) {
if ((ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_f)) == 9LL)) {
return 3LL;
}
return 0LL;
}
int64_t ache_v_r = ache_u_builtin_ret(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f))); (void)ache_v_r;
if ((ache_v_r >= 0LL)) {
return ache_v_r;
}
if (ache_u_is_struct(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)))) {
return 7LL;
}
int64_t ache_v_fi = ache_u_fn_find(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f))); (void)ache_v_fi;
if ((ache_v_fi > 0LL)) {
return ache_arr_get(ache_v_fn_ret, ache_v_fi);
}
return 5LL;
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_f)), "field") == 0)) {
return 10LL;
}
return 5LL;
}
return 5LL;
}
void ache_u_register_structs(__attribute__((unused)) int64_t ache_v_prog) {
int64_t ache_v_c = ache_arr_get(ache_v_nchild, ache_v_prog); (void)ache_v_c;
while ((ache_v_c >= 0LL)) {
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "struct") == 0) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "enum") == 0))) {
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "struct") == 0) && ache_u_is_reserved(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))))) {
(void)((ache_v_check_node = ache_v_c));
(void)(ache_u_check_die("reserved builtin name", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
if (((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)), "int") == 0) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)), "float") == 0)) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)), "bool") == 0)) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)), "string") == 0))) {
(void)((ache_v_check_node = ache_v_c));
(void)(ache_u_check_die("reserved type name", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
if ((ache_u_st_find(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))) > 0LL)) {
(void)((ache_v_check_node = ache_v_c));
(void)(ache_u_check_die("duplicate type", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
AcheMap* ache_v_members = ache_map_new(); (void)ache_v_members;
int64_t ache_v_nmembers = 0LL; (void)ache_v_nmembers;
int64_t ache_v_p = ache_arr_get(ache_v_nchild, ache_v_c); (void)ache_v_p;
while ((ache_v_p >= 0LL)) {
if (({ AcheMap* _a0 = ache_v_members; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); ache_map_has(_a0, _a1); })) {
const char* ache_v_what = "variant"; (void)ache_v_what;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "struct") == 0)) {
(void)((ache_v_what = "field"));
}
(void)(({ const char* _ache_eprint_v = ({ const char* _a1 = ache_str(ache_arr_get(ache_v_nline, ache_v_p)); const char* _a3 = ache_str(ache_arr_get(ache_v_ncol, ache_v_p)); const char* _a5 = ache_v_what; const char* _a7 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); const char* _a9 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)); ache_concat(11, (const char*[]){"error ", _a1, ":", _a3, ": duplicate ", _a5, " '", _a7, "' in '", _a9, "'"}); }); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(1LL));
}
(void)(({ AcheMap* _a0 = ache_v_members; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); int64_t _a2 = 1LL; ache_map_set(_a0, _a1, _a2); }));
(void)(({ int64_t _v = ache_v_nmembers; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_nmembers = _v; _v; }));
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
(void)(({ AcheArray* _a0 = ache_v_st_name; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "struct") == 0)) {
(void)(ache_arr_push(ache_v_st_arity, (int64_t)(uintptr_t)(ache_v_nmembers)));
}
else {
(void)(ache_arr_push(ache_v_st_arity, (int64_t)(uintptr_t)(-2LL)));
}
(void)(ache_arr_push(ache_v_st_var_count, (int64_t)(uintptr_t)(ache_v_nmembers)));
(void)(({ AcheMap* _a0 = ache_v_st_idx; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)); int64_t _a2 = ((int64_t)((uint64_t)((ache_v_st_name)->len) - (uint64_t)(1LL))); ache_map_set(_a0, _a1, _a2); }));
}
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
(void)((ache_v_c = ache_arr_get(ache_v_nchild, ache_v_prog)));
while ((ache_v_c >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "struct") == 0)) {
int64_t ache_v_p = ache_arr_get(ache_v_nchild, ache_v_c); (void)ache_v_p;
while ((ache_v_p >= 0LL)) {
(void)(({ AcheArray* _a0 = ache_v_fld_name; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(({ AcheArray* _a0 = ache_v_fld_ty; int64_t _a1 = ache_u_type_of_name(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(({ AcheArray* _a0 = ache_v_fld_owner; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(({ AcheArray* _a0 = ache_v_fld_aux; const char* _a1 = ((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); })); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
int64_t ache_v_fi = ((int64_t)((uint64_t)((ache_v_fld_name)->len) - (uint64_t)(1LL))); (void)ache_v_fi;
(void)(({ AcheMap* _a0 = ache_v_fld_idx; const char* _a1 = ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)); const char* _a2 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); ache_concat(3, (const char*[]){_a0, ".", _a2}); }); int64_t _a2 = ache_v_fi; ache_map_set(_a0, _a1, _a2); }));
if ((!({ AcheMap* _a0 = ache_v_fld_name_idx; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); ache_map_has(_a0, _a1); }))) {
(void)(({ AcheMap* _a0 = ache_v_fld_name_idx; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); int64_t _a2 = ache_v_fi; ache_map_set(_a0, _a1, _a2); }));
}
if ((!({ AcheMap* _a0 = ache_v_fld_owner_idx; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)); ache_map_has(_a0, _a1); }))) {
(void)(({ AcheMap* _a0 = ache_v_fld_owner_idx; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)); int64_t _a2 = ache_v_fi; ache_map_set(_a0, _a1, _a2); }));
}
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
}
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
(void)((ache_v_c = ache_arr_get(ache_v_nchild, ache_v_prog)));
while ((ache_v_c >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "enum") == 0)) {
int64_t ache_v_tag = 0LL; (void)ache_v_tag;
int64_t ache_v_p = ache_arr_get(ache_v_nchild, ache_v_c); (void)ache_v_p;
while ((ache_v_p >= 0LL)) {
int64_t ache_v_pt = 4LL; (void)ache_v_pt;
if ((ache_arr_get(ache_v_nchild, ache_v_p) >= 0LL)) {
(void)((ache_v_pt = ache_u_type_of_name(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); })))));
}
(void)(({ AcheArray* _a0 = ache_v_var_name; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(ache_arr_push(ache_v_var_ty, (int64_t)(uintptr_t)(ache_v_pt)));
(void)(ache_arr_push(ache_v_var_tag, (int64_t)(uintptr_t)(ache_v_tag)));
(void)(({ AcheMap* _a0 = ache_v_var_idx; const char* _a1 = ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)); const char* _a2 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); ache_concat(3, (const char*[]){_a0, ".", _a2}); }); int64_t _a2 = ((int64_t)((uint64_t)((ache_v_var_name)->len) - (uint64_t)(1LL))); ache_map_set(_a0, _a1, _a2); }));
(void)(({ int64_t _v = ache_v_tag; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tag = _v; _v; }));
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
}
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
int64_t ache_v_total = ((int64_t)((uint64_t)((ache_v_st_name)->len) - (uint64_t)(1LL))); (void)ache_v_total;
AcheArray* ache_v_indeg = ache_arr_of(1, (int64_t)(uintptr_t)(0LL)); (void)ache_v_indeg;
AcheArray* ache_v_head = ache_arr_of(1, (int64_t)(uintptr_t)(0LL)); (void)ache_v_head;
int64_t ache_v_i = 0LL; (void)ache_v_i;
while ((ache_v_i < ache_v_total)) {
(void)(ache_arr_push(ache_v_indeg, (int64_t)(uintptr_t)(0LL)));
(void)(ache_arr_push(ache_v_head, (int64_t)(uintptr_t)(-1LL)));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
AcheArray* ache_v_eto = ache_arr_of(1, (int64_t)(uintptr_t)(0LL)); (void)ache_v_eto;
AcheArray* ache_v_enext = ache_arr_of(1, (int64_t)(uintptr_t)(0LL)); (void)ache_v_enext;
int64_t ache_v_fi = 1LL; (void)ache_v_fi;
while (({ int64_t _a0 = ache_v_fi; int64_t _a1 = (ache_v_fld_name)->len; (_a0 < _a1); })) {
if (((ache_arr_get(ache_v_fld_ty, ache_v_fi) == 7LL) || (ache_arr_get(ache_v_fld_ty, ache_v_fi) == 10LL))) {
int64_t ache_v_owner = ache_u_st_find(((const char*)(uintptr_t)ache_arr_get(ache_v_fld_owner, ache_v_fi))); (void)ache_v_owner;
int64_t ache_v_dep = ache_u_st_find(((const char*)(uintptr_t)ache_arr_get(ache_v_fld_aux, ache_v_fi))); (void)ache_v_dep;
if (((ache_v_owner > 0LL) && (ache_v_dep > 0LL))) {
(void)(ache_arr_push(ache_v_eto, (int64_t)(uintptr_t)(ache_v_owner)));
(void)(({ AcheArray* _a0 = ache_v_enext; int64_t _a1 = ache_arr_get(ache_v_head, ache_v_dep); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(({ AcheArray* _a = ache_v_head; int64_t _i = ache_v_dep; int64_t _v = (int64_t)(uintptr_t)(((int64_t)((uint64_t)((ache_v_eto)->len) - (uint64_t)(1LL)))); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_indeg; int64_t _i = ache_v_owner; int64_t _o = ache_arr_get(_a, _i); int64_t _v = (int64_t)((uint64_t)(_o) + (uint64_t)(1LL)); ache_arr_set(_a, _i, _v); _v; }));
}
}
(void)(({ int64_t _v = ache_v_fi; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_fi = _v; _v; }));
}
AcheArray* ache_v_queue = ache_arr_of(1, (int64_t)(uintptr_t)(0LL)); (void)ache_v_queue;
(void)((ache_v_i = 1LL));
while ((ache_v_i <= ache_v_total)) {
if ((ache_arr_get(ache_v_indeg, ache_v_i) == 0LL)) {
(void)(ache_arr_push(ache_v_queue, (int64_t)(uintptr_t)(ache_v_i)));
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
int64_t ache_v_qh = 1LL; (void)ache_v_qh;
int64_t ache_v_done = 0LL; (void)ache_v_done;
while (({ int64_t _a0 = ache_v_qh; int64_t _a1 = (ache_v_queue)->len; (_a0 < _a1); })) {
int64_t ache_v_d = ache_arr_get(ache_v_queue, ache_v_qh); (void)ache_v_d;
(void)(({ int64_t _v = ache_v_qh; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_qh = _v; _v; }));
(void)(({ int64_t _v = ache_v_done; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_done = _v; _v; }));
int64_t ache_v_e = ache_arr_get(ache_v_head, ache_v_d); (void)ache_v_e;
while ((ache_v_e > 0LL)) {
(void)(({ AcheArray* _a = ache_v_indeg; int64_t _i = ache_arr_get(ache_v_eto, ache_v_e); int64_t _o = ache_arr_get(_a, _i); int64_t _v = (int64_t)((uint64_t)(_o) - (uint64_t)(1LL)); ache_arr_set(_a, _i, _v); _v; }));
if ((({ AcheArray* _a0 = ache_v_indeg; int64_t _a1 = ache_arr_get(ache_v_eto, ache_v_e); ache_arr_get(_a0, _a1); }) == 0LL)) {
(void)(({ AcheArray* _a0 = ache_v_queue; int64_t _a1 = ache_arr_get(ache_v_eto, ache_v_e); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
(void)((ache_v_e = ache_arr_get(ache_v_enext, ache_v_e)));
}
}
if ((ache_v_done < ache_v_total)) {
(void)(({ const char* _ache_eprint_v = "error: cyclic type definition (a struct cannot " "contain itself by value)"; fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(1LL));
}
(void)(ache_u_infer_gen_bump());
}
int64_t ache_u_fn_arity(__attribute__((unused)) const char* ache_v_name) {
int64_t ache_v_i = ache_u_fn_find(ache_v_name); (void)ache_v_i;
if ((ache_v_i > 0LL)) {
return ache_arr_get(ache_v_fn_arity_tab, ache_v_i);
}
return -1LL;
}
bool ache_u_is_reserved(__attribute__((unused)) const char* ache_v_name) {
if (((ache_v_reserved_idx)->len > 0LL)) {
return ache_map_has(ache_v_reserved_idx, ache_v_name);
}
AcheArray* ache_v_names = ache_arr_of(123, (int64_t)(uintptr_t)("print"), (int64_t)(uintptr_t)("len"), (int64_t)(uintptr_t)("push"), (int64_t)(uintptr_t)("pop"), (int64_t)(uintptr_t)("remove_at"), (int64_t)(uintptr_t)("insert"), (int64_t)(uintptr_t)("clear"), (int64_t)(uintptr_t)("truncate"), (int64_t)(uintptr_t)("swap"), (int64_t)(uintptr_t)("read_file"), (int64_t)(uintptr_t)("write_file"), (int64_t)(uintptr_t)("arg"), (int64_t)(uintptr_t)("arg_count"), (int64_t)(uintptr_t)("byte_at"), (int64_t)(uintptr_t)("slice"), (int64_t)(uintptr_t)("eprint"), (int64_t)(uintptr_t)("exit"), (int64_t)(uintptr_t)("map_new"), (int64_t)(uintptr_t)("map_get"), (int64_t)(uintptr_t)("map_has"), (int64_t)(uintptr_t)("map_set"), (int64_t)(uintptr_t)("map_len"), (int64_t)(uintptr_t)("map_remove"), (int64_t)(uintptr_t)("join"), (int64_t)(uintptr_t)("split"), (int64_t)(uintptr_t)("chr"), (int64_t)(uintptr_t)("str"), (int64_t)(uintptr_t)("parse_int"), (int64_t)(uintptr_t)("starts_with"), (int64_t)(uintptr_t)("contains"), (int64_t)(uintptr_t)("index_of"), (int64_t)(uintptr_t)("last_index_of"), (int64_t)(uintptr_t)("index_of_from"), (int64_t)(uintptr_t)("count"), (int64_t)(uintptr_t)("is_digit"), (int64_t)(uintptr_t)("is_alpha"), (int64_t)(uintptr_t)("is_space"), (int64_t)(uintptr_t)("is_upper"), (int64_t)(uintptr_t)("is_lower"), (int64_t)(uintptr_t)("is_hex_digit"), (int64_t)(uintptr_t)("is_nan"), (int64_t)(uintptr_t)("is_inf"), (int64_t)(uintptr_t)("is_finite"), (int64_t)(uintptr_t)("floor"), (int64_t)(uintptr_t)("ceil"), (int64_t)(uintptr_t)("sqrt"), (int64_t)(uintptr_t)("ends_with"), (int64_t)(uintptr_t)("map_get_or"), (int64_t)(uintptr_t)("to_int"), (int64_t)(uintptr_t)("to_float"), (int64_t)(uintptr_t)("parse_int_or"), (int64_t)(uintptr_t)("parse_float_or"), (int64_t)(uintptr_t)("round"), (int64_t)(uintptr_t)("trunc"), (int64_t)(uintptr_t)("strip_prefix"), (int64_t)(uintptr_t)("strip_suffix"), (int64_t)(uintptr_t)("split_once"), (int64_t)(uintptr_t)("rsplit_once"), (int64_t)(uintptr_t)("replace"), (int64_t)(uintptr_t)("repeat"), (int64_t)(uintptr_t)("trim"), (int64_t)(uintptr_t)("trim_chars"), (int64_t)(uintptr_t)("pad_left"), (int64_t)(uintptr_t)("pad_right"), (int64_t)(uintptr_t)("trim_start"), (int64_t)(uintptr_t)("trim_end"), (int64_t)(uintptr_t)("upper"), (int64_t)(uintptr_t)("lower"), (int64_t)(uintptr_t)("map_keys"), (int64_t)(uintptr_t)("parse_float"), (int64_t)(uintptr_t)("str_float"), (int64_t)(uintptr_t)("fields"), (int64_t)(uintptr_t)("lines"), (int64_t)(uintptr_t)("env_get"), (int64_t)(uintptr_t)("env_has"), (int64_t)(uintptr_t)("env_set"), (int64_t)(uintptr_t)("env_unset"), (int64_t)(uintptr_t)("cwd"), (int64_t)(uintptr_t)("chdir"), (int64_t)(uintptr_t)("pid"), (int64_t)(uintptr_t)("append_file"), (int64_t)(uintptr_t)("sort"), (int64_t)(uintptr_t)("read_line"), (int64_t)(uintptr_t)("read_stdin"), (int64_t)(uintptr_t)("write_bytes"), (int64_t)(uintptr_t)("make_executable"), (int64_t)(uintptr_t)("now_ms"), (int64_t)(uintptr_t)("monotonic_ms"), (int64_t)(uintptr_t)("sleep_ms"), (int64_t)(uintptr_t)("abs"), (int64_t)(uintptr_t)("min"), (int64_t)(uintptr_t)("max"), (int64_t)(uintptr_t)("gcd"), (int64_t)(uintptr_t)("lcm"), (int64_t)(uintptr_t)("sort_strings"), (int64_t)(uintptr_t)("clamp"), (int64_t)(uintptr_t)("signum"), (int64_t)(uintptr_t)("pow_int"), (int64_t)(uintptr_t)("capitalize"), (int64_t)(uintptr_t)("is_alnum"), (int64_t)(uintptr_t)("reverse"), (int64_t)(uintptr_t)("list_dir"), (int64_t)(uintptr_t)("path_join"), (int64_t)(uintptr_t)("path_dir"), (int64_t)(uintptr_t)("path_base"), (int64_t)(uintptr_t)("path_ext"), (int64_t)(uintptr_t)("path_stem"), (int64_t)(uintptr_t)("to_bytes"), (int64_t)(uintptr_t)("from_bytes"), (int64_t)(uintptr_t)("file_exists"), (int64_t)(uintptr_t)("is_dir"), (int64_t)(uintptr_t)("is_file"), (int64_t)(uintptr_t)("file_size"), (int64_t)(uintptr_t)("file_readable"), (int64_t)(uintptr_t)("mkdir"), (int64_t)(uintptr_t)("mkdir_all"), (int64_t)(uintptr_t)("remove_file"), (int64_t)(uintptr_t)("rename_file"), (int64_t)(uintptr_t)("copy_file"), (int64_t)(uintptr_t)("copy"), (int64_t)(uintptr_t)("map_values"), (int64_t)(uintptr_t)("read_bytes"), (int64_t)(uintptr_t)("remove_dir")); (void)ache_v_names;
{ AcheArray* _a0 = ache_arr_snapshot(ache_v_names); int64_t _n0 = _a0->len;
for (int64_t _i0 = 0; _i0 < _n0; _i0++) { const char* ache_v_n = (const char*)(uintptr_t)_a0->data[_i0]; (void)ache_v_n;
(void)(ache_map_set(ache_v_reserved_idx, ache_v_n, 1LL));
} free(_a0->data); free(_a0); }
return ache_map_has(ache_v_reserved_idx, ache_v_name);
}
const char* ache_u_expr_type_name(__attribute__((unused)) int64_t ache_v_idx) {
const char* ache_v_kind = ((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_idx)); (void)ache_v_kind;
if ((strcmp(ache_v_kind, "ident") == 0)) {
int64_t ache_v_li = ache_u_local_find(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))); (void)ache_v_li;
if ((ache_v_li > 0LL)) {
return ((const char*)(uintptr_t)ache_arr_get(ache_v_sym_tname, ache_v_li));
}
int64_t ache_v_gi = ache_u_global_lookup(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))); (void)ache_v_gi;
if ((ache_v_gi > 0LL)) {
return ((const char*)(uintptr_t)ache_arr_get(ache_v_g_tname, ache_v_gi));
}
return "";
}
if ((strcmp(ache_v_kind, "field") == 0)) {
int64_t ache_v_base = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_base;
if ((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "ident") == 0) && ache_u_is_enum(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base)))) && (ache_u_lookup_mutable(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base))) < 0LL))) {
return ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base));
}
const char* ache_v_owner = ache_u_expr_type_name(ache_v_base); (void)ache_v_owner;
if ((strcmp(ache_v_owner, "") == 0)) {
return "";
}
int64_t ache_v_fi = ({ const char* _a0 = ache_v_owner; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)); ache_u_fld_find(_a0, _a1); }); (void)ache_v_fi;
if ((ache_v_fi > 0LL)) {
return ((const char*)(uintptr_t)ache_arr_get(ache_v_fld_aux, ache_v_fi));
}
return "";
}
if ((strcmp(ache_v_kind, "call") == 0)) {
int64_t ache_v_f = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_f;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_f)), "field") == 0)) {
int64_t ache_v_base = ache_arr_get(ache_v_nchild, ache_v_f); (void)ache_v_base;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "ident") == 0)) {
return ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base));
}
return "";
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_f)), "ident") == 0)) {
if (ache_u_is_struct(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)))) {
return ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f));
}
int64_t ache_v_fi = ache_u_fn_find(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f))); (void)ache_v_fi;
if ((ache_v_fi > 0LL)) {
return ((const char*)(uintptr_t)ache_arr_get(ache_v_fn_ret_name, ache_v_fi));
}
}
return "";
}
if (((strcmp(ache_v_kind, "bin") == 0) && ache_u_is_assign_op(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))))) {
return ache_u_expr_type_name(ache_arr_get(ache_v_nchild, ache_v_idx));
}
if ((strcmp(ache_v_kind, "match") == 0)) {
int64_t ache_v_arm = ({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_idx); ache_arr_get(_a0, _a1); }); (void)ache_v_arm;
if ((ache_v_arm >= 0LL)) {
return ache_u_expr_type_name(({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_arm); ache_arr_get(_a0, _a1); }));
}
}
return "";
}
void ache_u_check_same_type_name(__attribute__((unused)) int64_t ache_v_expr, __attribute__((unused)) const char* ache_v_want, __attribute__((unused)) const char* ache_v_what, __attribute__((unused)) const char* ache_v_ctx) {
if ((strcmp(ache_v_want, "") == 0)) {
return;
}
const char* ache_v_got = ache_u_expr_type_name(ache_v_expr); (void)ache_v_got;
if (((strcmp(ache_v_got, "") != 0) && (strcmp(ache_v_got, ache_v_want) != 0))) {
(void)(ache_u_check_die(ache_v_what, ache_v_ctx));
}
}
void ache_u_check_mutable_place(__attribute__((unused)) int64_t ache_v_a0, __attribute__((unused)) const char* ache_v_immut_msg, __attribute__((unused)) const char* ache_v_place_msg, __attribute__((unused)) const char* ache_v_name) {
int64_t ache_v_base = ache_v_a0; (void)ache_v_base;
while (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "field") == 0) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "index") == 0))) {
(void)((ache_v_base = ache_arr_get(ache_v_nchild, ache_v_base)));
}
(void)((ache_v_check_node = ache_v_a0));
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "ident") != 0)) {
(void)(ache_u_check_die(ache_v_place_msg, ache_v_name));
}
(void)((ache_v_check_node = ache_v_base));
if ((ache_u_lookup_mutable(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base))) == 0LL)) {
(void)(({ const char* _a0 = ache_v_immut_msg; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base)); ache_u_check_die(_a0, _a1); }));
}
}
void ache_u_check_stmt(__attribute__((unused)) int64_t ache_v_idx) {
(void)((ache_v_check_node = ache_v_idx));
const char* ache_v_kind = ((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_idx)); (void)ache_v_kind;
if ((strcmp(ache_v_kind, "let") == 0)) {
if (ache_u_is_reserved(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)))) {
(void)(ache_u_check_die("reserved builtin name", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))));
}
(void)(ache_u_check_expr(ache_arr_get(ache_v_nchild, ache_v_idx)));
if ((ache_u_infer(ache_arr_get(ache_v_nchild, ache_v_idx)) == 4LL)) {
(void)((ache_v_check_node = ache_v_idx));
(void)(ache_u_check_die("cannot bind a void value to", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))));
}
if (((ache_arr_get(ache_v_nflag, ache_v_idx) == 1LL) && ache_u_expr_aliases_immutable(ache_arr_get(ache_v_nchild, ache_v_idx), " "))) {
(void)((ache_v_check_node = ache_v_idx));
(void)(ache_u_check_die("cannot bind a mutable alias of an immutable value to", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))));
}
int64_t ache_v_ty = ache_u_infer(ache_arr_get(ache_v_nchild, ache_v_idx)); (void)ache_v_ty;
const char* ache_v_tname = ache_u_expr_type_name(ache_arr_get(ache_v_nchild, ache_v_idx)); (void)ache_v_tname;
(void)(({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)); int64_t _a1 = ache_v_ty; const char* _a2 = ache_v_tname; int64_t _a3 = ache_arr_get(ache_v_nflag, ache_v_idx); ache_u_sym_add(_a0, _a1, _a2, _a3); }));
}
else if ((strcmp(ache_v_kind, "if") == 0)) {
(void)(ache_u_check_expr(ache_u_child_at(ache_v_idx, 0LL)));
int64_t ache_v_ct = ache_u_infer(ache_u_child_at(ache_v_idx, 0LL)); (void)ache_v_ct;
if (((ache_v_ct != 2LL) && (ache_v_ct != 5LL))) {
(void)((ache_v_check_node = ache_v_idx));
(void)(ache_u_check_die("if condition must be bool in", "if"));
}
(void)(ache_u_check_block(ache_u_child_at(ache_v_idx, 1LL)));
int64_t ache_v_e = ache_u_child_at(ache_v_idx, 2LL); (void)ache_v_e;
if ((ache_v_e >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_e)), "if") == 0)) {
(void)(ache_u_check_stmt(ache_v_e));
}
else {
(void)(ache_u_check_block(ache_v_e));
}
}
}
else if ((strcmp(ache_v_kind, "while") == 0)) {
(void)(ache_u_check_expr(ache_u_child_at(ache_v_idx, 0LL)));
int64_t ache_v_ct = ache_u_infer(ache_u_child_at(ache_v_idx, 0LL)); (void)ache_v_ct;
if (((ache_v_ct != 2LL) && (ache_v_ct != 5LL))) {
(void)((ache_v_check_node = ache_v_idx));
(void)(ache_u_check_die("while condition must be bool in", "while"));
}
(void)(({ int64_t _v = ache_v_loop_depth; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_loop_depth = _v; _v; }));
(void)(ache_u_check_block(ache_u_child_at(ache_v_idx, 1LL)));
(void)(({ int64_t _v = ache_v_loop_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_loop_depth = _v; _v; }));
}
else if ((strcmp(ache_v_kind, "for") == 0)) {
int64_t ache_v_it = ache_u_child_at(ache_v_idx, 0LL); (void)ache_v_it;
(void)((ache_v_range_ok = 0LL));
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_it)), "bin") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_it)), "..") == 0))) {
(void)((ache_v_range_ok = 1LL));
}
(void)(ache_u_check_expr(ache_v_it));
(void)((ache_v_range_ok = 0LL));
(void)((ache_v_check_node = ache_v_it));
int64_t ache_v_tt = ache_u_infer(ache_v_it); (void)ache_v_tt;
bool ache_v_is_range = ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_it)), "bin") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_it)), "..") == 0)); (void)ache_v_is_range;
if (((((!ache_v_is_range) && (ache_v_tt != 6LL)) && (ache_v_tt != 9LL)) && (ache_v_tt != 5LL))) {
(void)(ache_u_check_die("for needs a range or array in", "for"));
}
if (ache_v_is_range) {
int64_t ache_v_lo = ache_arr_get(ache_v_nchild, ache_v_it); (void)ache_v_lo;
int64_t ache_v_hi = ache_arr_get(ache_v_nnext, ache_v_lo); (void)ache_v_hi;
if ((((ache_u_infer(ache_v_lo) != 0LL) && (ache_u_infer(ache_v_lo) != 5LL)) || ((ache_u_infer(ache_v_hi) != 0LL) && (ache_u_infer(ache_v_hi) != 5LL)))) {
(void)(ache_u_check_die("range bounds must be int in", "for"));
}
}
(void)((ache_v_check_node = ache_v_idx));
if (ache_u_is_reserved(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)))) {
(void)(ache_u_check_die("reserved builtin name", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))));
}
int64_t ache_v_saved = ache_v_nsyms; (void)ache_v_saved;
int64_t ache_v_ty = 0LL; (void)ache_v_ty;
if ((ache_u_infer(ache_u_child_at(ache_v_idx, 0LL)) == 9LL)) {
(void)((ache_v_ty = 3LL));
}
(void)(({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)); int64_t _a1 = ache_v_ty; const char* _a2 = ""; int64_t _a3 = 0LL; ache_u_sym_add(_a0, _a1, _a2, _a3); }));
(void)(({ int64_t _v = ache_v_loop_depth; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_loop_depth = _v; _v; }));
(void)(ache_u_check_block(ache_u_child_at(ache_v_idx, 1LL)));
(void)(({ int64_t _v = ache_v_loop_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_loop_depth = _v; _v; }));
(void)(ache_u_locals_truncate(ache_v_saved));
}
else if ((strcmp(ache_v_kind, "return") == 0)) {
if ((ache_arr_get(ache_v_nchild, ache_v_idx) >= 0LL)) {
(void)(ache_u_check_expr(ache_arr_get(ache_v_nchild, ache_v_idx)));
(void)((ache_v_check_node = ache_v_idx));
int64_t ache_v_t = ache_u_infer(ache_arr_get(ache_v_nchild, ache_v_idx)); (void)ache_v_t;
if ((((ache_v_cur_ret_ty != 5LL) && (ache_v_t != 5LL)) && (ache_v_t != ache_v_cur_ret_ty))) {
(void)(ache_u_check_die("return type mismatch in", "return"));
}
if (((ache_v_cur_ret_ty == 7LL) || (ache_v_cur_ret_ty == 10LL))) {
(void)(({ int64_t _a0 = ache_arr_get(ache_v_nchild, ache_v_idx); const char* _a1 = ache_v_cur_ret_name; const char* _a2 = "return type mismatch in"; const char* _a3 = "return"; ache_u_check_same_type_name(_a0, _a1, _a2, _a3); }));
}
}
else if (((ache_v_cur_ret_ty != 4LL) && (ache_v_cur_ret_ty != 5LL))) {
(void)(ache_u_check_die("missing return value in", "return"));
}
}
else if ((strcmp(ache_v_kind, "expr") == 0)) {
if ((ache_arr_get(ache_v_nchild, ache_v_idx) >= 0LL)) {
(void)(ache_u_check_expr(ache_arr_get(ache_v_nchild, ache_v_idx)));
}
}
else if (((strcmp(ache_v_kind, "break") == 0) || (strcmp(ache_v_kind, "continue") == 0))) {
if ((ache_v_loop_depth == 0LL)) {
(void)(ache_u_check_die("break/continue outside loop:", ache_v_kind));
}
}
else {
(void)(({ const char* _ache_eprint_v = ({ const char* _a1 = ache_v_kind; const char* _a3 = ache_u_esc(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))); ache_concat(5, (const char*[]){"codegen error: unsupported statement (", _a1, " ", _a3, ")"}); }); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(1LL));
}
}
void ache_u_check_block(__attribute__((unused)) int64_t ache_v_idx) {
int64_t ache_v_saved = ache_v_nsyms; (void)ache_v_saved;
int64_t ache_v_c = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_c;
while ((ache_v_c >= 0LL)) {
(void)(ache_u_check_stmt(ache_v_c));
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
(void)(ache_u_locals_truncate(ache_v_saved));
}
bool ache_u_is_assign_op(__attribute__((unused)) const char* ache_v_op) {
return (((((((((((strcmp(ache_v_op, "=") == 0) || (strcmp(ache_v_op, "+=") == 0)) || (strcmp(ache_v_op, "-=") == 0)) || (strcmp(ache_v_op, "*=") == 0)) || (strcmp(ache_v_op, "/=") == 0)) || (strcmp(ache_v_op, "%=") == 0)) || (strcmp(ache_v_op, "&=") == 0)) || (strcmp(ache_v_op, "|=") == 0)) || (strcmp(ache_v_op, "^=") == 0)) || (strcmp(ache_v_op, "<<=") == 0)) || (strcmp(ache_v_op, ">>=") == 0));
}
int64_t ache_u_builtin_arity(__attribute__((unused)) const char* ache_v_name) {
if (((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((strcmp(ache_v_name, "read_file") == 0) || (strcmp(ache_v_name, "arg") == 0)) || (strcmp(ache_v_name, "exit") == 0)) || (strcmp(ache_v_name, "eprint") == 0)) || (strcmp(ache_v_name, "map_len") == 0)) || (strcmp(ache_v_name, "chr") == 0)) || (strcmp(ache_v_name, "str") == 0)) || (strcmp(ache_v_name, "parse_int") == 0)) || (strcmp(ache_v_name, "trim") == 0)) || (strcmp(ache_v_name, "trim_start") == 0)) || (strcmp(ache_v_name, "trim_end") == 0)) || (strcmp(ache_v_name, "upper") == 0)) || (strcmp(ache_v_name, "lower") == 0)) || (strcmp(ache_v_name, "parse_float") == 0)) || (strcmp(ache_v_name, "str_float") == 0)) || (strcmp(ache_v_name, "map_keys") == 0)) || (strcmp(ache_v_name, "fields") == 0)) || (strcmp(ache_v_name, "lines") == 0)) || (strcmp(ache_v_name, "env_get") == 0)) || (strcmp(ache_v_name, "map_values") == 0)) || (strcmp(ache_v_name, "env_has") == 0)) || (strcmp(ache_v_name, "env_unset") == 0)) || (strcmp(ache_v_name, "chdir") == 0)) || (strcmp(ache_v_name, "make_executable") == 0)) || (strcmp(ache_v_name, "sleep_ms") == 0)) || (strcmp(ache_v_name, "list_dir") == 0)) || (strcmp(ache_v_name, "path_dir") == 0)) || (strcmp(ache_v_name, "path_base") == 0)) || (strcmp(ache_v_name, "path_ext") == 0)) || (strcmp(ache_v_name, "path_stem") == 0)) || (strcmp(ache_v_name, "to_bytes") == 0)) || (strcmp(ache_v_name, "from_bytes") == 0)) || (strcmp(ache_v_name, "file_exists") == 0)) || (strcmp(ache_v_name, "is_dir") == 0)) || (strcmp(ache_v_name, "is_file") == 0)) || (strcmp(ache_v_name, "file_size") == 0)) || (strcmp(ache_v_name, "mkdir") == 0)) || (strcmp(ache_v_name, "mkdir_all") == 0)) || (strcmp(ache_v_name, "remove_file") == 0)) || (strcmp(ache_v_name, "read_bytes") == 0)) || (strcmp(ache_v_name, "remove_dir") == 0)) || (strcmp(ache_v_name, "file_readable") == 0)) || (strcmp(ache_v_name, "is_digit") == 0)) || (strcmp(ache_v_name, "is_alpha") == 0)) || (strcmp(ache_v_name, "is_space") == 0)) || (strcmp(ache_v_name, "is_upper") == 0)) || (strcmp(ache_v_name, "is_lower") == 0)) || (strcmp(ache_v_name, "is_hex_digit") == 0)) || (strcmp(ache_v_name, "is_alnum") == 0)) || (strcmp(ache_v_name, "capitalize") == 0)) || (strcmp(ache_v_name, "is_nan") == 0)) || (strcmp(ache_v_name, "is_inf") == 0)) || (strcmp(ache_v_name, "is_finite") == 0)) || (strcmp(ache_v_name, "floor") == 0)) || (strcmp(ache_v_name, "ceil") == 0)) || (strcmp(ache_v_name, "sqrt") == 0)) || (strcmp(ache_v_name, "to_int") == 0)) || (strcmp(ache_v_name, "to_float") == 0)) || (strcmp(ache_v_name, "round") == 0)) || (strcmp(ache_v_name, "trunc") == 0))) {
return 1LL;
}
if (((((((((((((((((((((((((((((((((((((strcmp(ache_v_name, "write_file") == 0) || (strcmp(ache_v_name, "append_file") == 0)) || (strcmp(ache_v_name, "write_bytes") == 0)) || (strcmp(ache_v_name, "byte_at") == 0)) || (strcmp(ache_v_name, "map_get") == 0)) || (strcmp(ache_v_name, "map_has") == 0)) || (strcmp(ache_v_name, "map_remove") == 0)) || (strcmp(ache_v_name, "join") == 0)) || (strcmp(ache_v_name, "split") == 0)) || (strcmp(ache_v_name, "starts_with") == 0)) || (strcmp(ache_v_name, "ends_with") == 0)) || (strcmp(ache_v_name, "repeat") == 0)) || (strcmp(ache_v_name, "parse_int_or") == 0)) || (strcmp(ache_v_name, "parse_float_or") == 0)) || (strcmp(ache_v_name, "gcd") == 0)) || (strcmp(ache_v_name, "lcm") == 0)) || (strcmp(ache_v_name, "strip_prefix") == 0)) || (strcmp(ache_v_name, "strip_suffix") == 0)) || (strcmp(ache_v_name, "split_once") == 0)) || (strcmp(ache_v_name, "rsplit_once") == 0)) || (strcmp(ache_v_name, "map_has") == 0)) || (strcmp(ache_v_name, "join") == 0)) || (strcmp(ache_v_name, "split") == 0)) || (strcmp(ache_v_name, "starts_with") == 0)) || (strcmp(ache_v_name, "contains") == 0)) || (strcmp(ache_v_name, "ends_with") == 0)) || (strcmp(ache_v_name, "index_of") == 0)) || (strcmp(ache_v_name, "last_index_of") == 0)) || (strcmp(ache_v_name, "count") == 0)) || (strcmp(ache_v_name, "repeat") == 0)) || (strcmp(ache_v_name, "pow_int") == 0)) || (strcmp(ache_v_name, "trim_chars") == 0)) || (strcmp(ache_v_name, "path_join") == 0)) || (strcmp(ache_v_name, "env_set") == 0)) || (strcmp(ache_v_name, "rename_file") == 0)) || (strcmp(ache_v_name, "copy_file") == 0))) {
return 2LL;
}
if (((((((strcmp(ache_v_name, "map_set") == 0) || (strcmp(ache_v_name, "map_get_or") == 0)) || (strcmp(ache_v_name, "replace") == 0)) || (strcmp(ache_v_name, "pad_left") == 0)) || (strcmp(ache_v_name, "pad_right") == 0)) || (strcmp(ache_v_name, "index_of_from") == 0))) {
return 3LL;
}
if (((((((((strcmp(ache_v_name, "arg_count") == 0) || (strcmp(ache_v_name, "map_new") == 0)) || (strcmp(ache_v_name, "read_line") == 0)) || (strcmp(ache_v_name, "read_stdin") == 0)) || (strcmp(ache_v_name, "now_ms") == 0)) || (strcmp(ache_v_name, "monotonic_ms") == 0)) || (strcmp(ache_v_name, "cwd") == 0)) || (strcmp(ache_v_name, "pid") == 0))) {
return 0LL;
}
return -1LL;
}
int64_t ache_u_builtin_arg_ty(__attribute__((unused)) const char* ache_v_name, __attribute__((unused)) int64_t ache_v_ai) {
if ((strcmp(ache_v_name, "eprint") == 0)) {
return -1LL;
}
if ((((((((((((((((((((((((((((((((((((((strcmp(ache_v_name, "read_file") == 0) || (strcmp(ache_v_name, "parse_int") == 0)) || (strcmp(ache_v_name, "trim") == 0)) || (strcmp(ache_v_name, "trim_start") == 0)) || (strcmp(ache_v_name, "trim_end") == 0)) || (strcmp(ache_v_name, "upper") == 0)) || (strcmp(ache_v_name, "lower") == 0)) || (strcmp(ache_v_name, "parse_float") == 0)) || (strcmp(ache_v_name, "fields") == 0)) || (strcmp(ache_v_name, "lines") == 0)) || (strcmp(ache_v_name, "env_get") == 0)) || (strcmp(ache_v_name, "upper") == 0)) || (strcmp(ache_v_name, "lower") == 0)) || (strcmp(ache_v_name, "capitalize") == 0)) || (strcmp(ache_v_name, "parse_float") == 0)) || (strcmp(ache_v_name, "fields") == 0)) || (strcmp(ache_v_name, "env_get") == 0)) || (strcmp(ache_v_name, "env_has") == 0)) || (strcmp(ache_v_name, "env_unset") == 0)) || (strcmp(ache_v_name, "chdir") == 0)) || (strcmp(ache_v_name, "make_executable") == 0)) || (strcmp(ache_v_name, "list_dir") == 0)) || (strcmp(ache_v_name, "path_dir") == 0)) || (strcmp(ache_v_name, "path_base") == 0)) || (strcmp(ache_v_name, "path_ext") == 0)) || (strcmp(ache_v_name, "path_stem") == 0)) || (strcmp(ache_v_name, "to_bytes") == 0)) || (strcmp(ache_v_name, "file_exists") == 0)) || (strcmp(ache_v_name, "is_dir") == 0)) || (strcmp(ache_v_name, "is_file") == 0)) || (strcmp(ache_v_name, "file_size") == 0)) || (strcmp(ache_v_name, "mkdir") == 0)) || (strcmp(ache_v_name, "mkdir_all") == 0)) || (strcmp(ache_v_name, "remove_file") == 0)) || (strcmp(ache_v_name, "read_bytes") == 0)) || (strcmp(ache_v_name, "remove_dir") == 0)) || (strcmp(ache_v_name, "file_readable") == 0))) {
return 3LL;
}
if ((strcmp(ache_v_name, "from_bytes") == 0)) {
return 6LL;
}
if ((((((((((((((((strcmp(ache_v_name, "arg") == 0) || (strcmp(ache_v_name, "exit") == 0)) || (strcmp(ache_v_name, "chr") == 0)) || (strcmp(ache_v_name, "str") == 0)) || (strcmp(ache_v_name, "sleep_ms") == 0)) || (strcmp(ache_v_name, "is_digit") == 0)) || (strcmp(ache_v_name, "is_alpha") == 0)) || (strcmp(ache_v_name, "is_space") == 0)) || (strcmp(ache_v_name, "is_upper") == 0)) || (strcmp(ache_v_name, "is_lower") == 0)) || (strcmp(ache_v_name, "is_hex_digit") == 0)) || (strcmp(ache_v_name, "to_float") == 0)) || (strcmp(ache_v_name, "is_space") == 0)) || (strcmp(ache_v_name, "is_alnum") == 0)) || (strcmp(ache_v_name, "pow_int") == 0))) {
return 0LL;
}
if (((((((((((strcmp(ache_v_name, "str_float") == 0) || (strcmp(ache_v_name, "is_nan") == 0)) || (strcmp(ache_v_name, "is_inf") == 0)) || (strcmp(ache_v_name, "is_finite") == 0)) || (strcmp(ache_v_name, "floor") == 0)) || (strcmp(ache_v_name, "ceil") == 0)) || (strcmp(ache_v_name, "sqrt") == 0)) || (strcmp(ache_v_name, "to_int") == 0)) || (strcmp(ache_v_name, "round") == 0)) || (strcmp(ache_v_name, "trunc") == 0))) {
return 1LL;
}
if ((((strcmp(ache_v_name, "map_len") == 0) || (strcmp(ache_v_name, "map_keys") == 0)) || (strcmp(ache_v_name, "map_values") == 0))) {
return 8LL;
}
if ((((((((((((((((strcmp(ache_v_name, "write_file") == 0) || (strcmp(ache_v_name, "append_file") == 0)) || (strcmp(ache_v_name, "split") == 0)) || (strcmp(ache_v_name, "starts_with") == 0)) || (strcmp(ache_v_name, "ends_with") == 0)) || (strcmp(ache_v_name, "strip_prefix") == 0)) || (strcmp(ache_v_name, "strip_suffix") == 0)) || (strcmp(ache_v_name, "split_once") == 0)) || (strcmp(ache_v_name, "rsplit_once") == 0)) || (strcmp(ache_v_name, "trim_chars") == 0)) || (strcmp(ache_v_name, "replace") == 0)) || (strcmp(ache_v_name, "path_join") == 0)) || (strcmp(ache_v_name, "env_set") == 0)) || (strcmp(ache_v_name, "rename_file") == 0)) || (strcmp(ache_v_name, "copy_file") == 0))) {
return 3LL;
}
if ((strcmp(ache_v_name, "parse_int_or") == 0)) {
if ((ache_v_ai == 0LL)) {
return 3LL;
}
return 0LL;
}
if ((strcmp(ache_v_name, "parse_float_or") == 0)) {
if ((ache_v_ai == 0LL)) {
return 3LL;
}
return 1LL;
}
if (((strcmp(ache_v_name, "gcd") == 0) || (strcmp(ache_v_name, "lcm") == 0))) {
return 0LL;
}
if ((strcmp(ache_v_name, "index_of_from") == 0)) {
if ((ache_v_ai == 2LL)) {
return 0LL;
}
return 3LL;
}
if (((strcmp(ache_v_name, "pad_left") == 0) || (strcmp(ache_v_name, "pad_right") == 0))) {
if ((ache_v_ai == 1LL)) {
return 0LL;
}
return 3LL;
}
if (((strcmp(ache_v_name, "byte_at") == 0) || (strcmp(ache_v_name, "repeat") == 0))) {
if ((ache_v_ai == 0LL)) {
return 3LL;
}
return 0LL;
}
if ((((strcmp(ache_v_name, "map_get") == 0) || (strcmp(ache_v_name, "map_has") == 0)) || (strcmp(ache_v_name, "map_remove") == 0))) {
if ((ache_v_ai == 0LL)) {
return 8LL;
}
return 3LL;
}
if (((strcmp(ache_v_name, "map_set") == 0) || (strcmp(ache_v_name, "map_get_or") == 0))) {
if ((ache_v_ai == 0LL)) {
return 8LL;
}
if ((ache_v_ai == 1LL)) {
return 3LL;
}
return 0LL;
}
if ((strcmp(ache_v_name, "write_bytes") == 0)) {
if ((ache_v_ai == 0LL)) {
return 3LL;
}
return 6LL;
}
if ((strcmp(ache_v_name, "join") == 0)) {
if ((ache_v_ai == 0LL)) {
return 9LL;
}
return 3LL;
}
return 5LL;
}
void ache_u_check_call(__attribute__((unused)) int64_t ache_v_idx) {
int64_t ache_v_f = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_f;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_f)), "field") == 0)) {
int64_t ache_v_base = ache_arr_get(ache_v_nchild, ache_v_f); (void)ache_v_base;
(void)((ache_v_check_node = ache_v_f));
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "ident") != 0) || (!ache_u_is_enum(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base)))))) {
(void)(ache_u_check_die("unknown variant", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f))));
}
if ((({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base)); const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)); ache_u_variant_tag(_a0, _a1); }) < 0LL)) {
(void)(ache_u_check_die("unknown variant", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f))));
}
int64_t ache_v_pt = ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base)); const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)); ache_u_variant_payload(_a0, _a1); }); (void)ache_v_pt;
int64_t ache_v_nargs = 0LL; (void)ache_v_nargs;
int64_t ache_v_a = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a;
while ((ache_v_a >= 0LL)) {
(void)(ache_u_check_expr(ache_v_a));
(void)(({ int64_t _v = ache_v_nargs; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_nargs = _v; _v; }));
(void)((ache_v_a = ache_arr_get(ache_v_nnext, ache_v_a)));
}
(void)((ache_v_check_node = ache_v_f));
if ((ache_v_pt == 4LL)) {
(void)(ache_u_check_die("variant takes no payload, write it without parentheses:", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f))));
}
if ((ache_v_nargs != 1LL)) {
(void)(ache_u_check_die("variant takes exactly one payload argument:", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f))));
}
int64_t ache_v_at = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_f)); (void)ache_v_at;
if (((ache_v_at != 5LL) && (ache_v_at != ache_v_pt))) {
(void)(ache_u_check_die("variant payload type mismatch:", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f))));
}
return;
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_f)), "ident") != 0)) {
(void)(ache_u_check_expr(ache_v_f));
int64_t ache_v_a = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a;
while ((ache_v_a >= 0LL)) {
(void)(ache_u_check_expr(ache_v_a));
(void)((ache_v_a = ache_arr_get(ache_v_nnext, ache_v_a)));
}
(void)((ache_v_check_node = ache_v_idx));
(void)(ache_u_check_die("call target must be a function name in", "call"));
return;
}
if (((ache_u_lookup_mutable(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f))) >= 0LL) && (!ache_u_is_reserved(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)))))) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("variable shadows the function or type", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f))));
}
int64_t ache_v_nargs = 0LL; (void)ache_v_nargs;
int64_t ache_v_a = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a;
while ((ache_v_a >= 0LL)) {
(void)(ache_u_check_expr(ache_v_a));
(void)(({ int64_t _v = ache_v_nargs; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_nargs = _v; _v; }));
(void)((ache_v_a = ache_arr_get(ache_v_nnext, ache_v_a)));
}
(void)((ache_v_check_node = ache_v_f));
const char* ache_v_name = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)); (void)ache_v_name;
if ((strcmp(ache_v_name, "print") == 0)) {
if ((ache_v_nargs != 1LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_t = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_f)); (void)ache_v_t;
if (((((((ache_v_t == 6LL) || (ache_v_t == 9LL)) || (ache_v_t == 8LL)) || (ache_v_t == 7LL)) || (ache_v_t == 10LL)) || (ache_v_t == 4LL))) {
(void)(ache_u_check_die("cannot print this type with", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "len") == 0)) {
if ((ache_v_nargs != 1LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_t = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_f)); (void)ache_v_t;
if (((((ache_v_t != 3LL) && (ache_v_t != 6LL)) && (ache_v_t != 9LL)) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("len needs string or array:", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "push") == 0)) {
if ((ache_v_nargs != 2LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
(void)(ache_u_check_mutable_place(ache_v_a0, "cannot push to immutable", "invalid push target:", ache_v_name));
(void)((ache_v_check_node = ache_v_f));
int64_t ache_v_t = ache_u_infer(ache_v_a0); (void)ache_v_t;
if ((((ache_v_t != 6LL) && (ache_v_t != 9LL)) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("push needs an array:", ache_v_name));
}
int64_t ache_v_vt = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_a0)); (void)ache_v_vt;
int64_t ache_v_want = 0LL; (void)ache_v_want;
if ((ache_v_t == 9LL)) {
(void)((ache_v_want = 3LL));
}
if (((ache_v_vt != ache_v_want) && (ache_v_vt != 5LL))) {
(void)(ache_u_check_die("push value type mismatch:", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "insert") == 0)) {
if ((ache_v_nargs != 3LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
(void)(ache_u_check_mutable_place(ache_v_a0, "cannot insert into immutable", "invalid insert target:", ache_v_name));
(void)((ache_v_check_node = ache_v_f));
int64_t ache_v_t = ache_u_infer(ache_v_a0); (void)ache_v_t;
if ((((ache_v_t != 6LL) && (ache_v_t != 9LL)) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("insert needs an array:", ache_v_name));
}
int64_t ache_v_it = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_a0)); (void)ache_v_it;
if (((ache_v_it != 0LL) && (ache_v_it != 5LL))) {
(void)(ache_u_check_die("insert index needs int:", ache_v_name));
}
int64_t ache_v_vt = ache_u_infer(({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nnext, ache_v_a0); ache_arr_get(_a0, _a1); })); (void)ache_v_vt;
int64_t ache_v_want = 0LL; (void)ache_v_want;
if ((ache_v_t == 9LL)) {
(void)((ache_v_want = 3LL));
}
if (((ache_v_vt != ache_v_want) && (ache_v_vt != 5LL))) {
(void)(ache_u_check_die("insert value type mismatch:", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "clear") == 0)) {
if ((ache_v_nargs != 1LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
(void)(ache_u_check_mutable_place(ache_v_a0, "cannot clear immutable", "invalid clear target:", ache_v_name));
(void)((ache_v_check_node = ache_v_f));
int64_t ache_v_t = ache_u_infer(ache_v_a0); (void)ache_v_t;
if ((((ache_v_t != 6LL) && (ache_v_t != 9LL)) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("clear needs an array:", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "truncate") == 0)) {
if ((ache_v_nargs != 2LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
(void)(ache_u_check_mutable_place(ache_v_a0, "cannot truncate immutable", "invalid truncate target:", ache_v_name));
(void)((ache_v_check_node = ache_v_f));
int64_t ache_v_t = ache_u_infer(ache_v_a0); (void)ache_v_t;
if ((((ache_v_t != 6LL) && (ache_v_t != 9LL)) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("truncate needs an array:", ache_v_name));
}
int64_t ache_v_it = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_a0)); (void)ache_v_it;
if (((ache_v_it != 0LL) && (ache_v_it != 5LL))) {
(void)(ache_u_check_die("truncate length needs int:", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "swap") == 0)) {
if ((ache_v_nargs != 3LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
(void)(ache_u_check_mutable_place(ache_v_a0, "cannot swap in immutable", "invalid swap target:", ache_v_name));
(void)((ache_v_check_node = ache_v_f));
int64_t ache_v_t = ache_u_infer(ache_v_a0); (void)ache_v_t;
if ((((ache_v_t != 6LL) && (ache_v_t != 9LL)) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("swap needs an array:", ache_v_name));
}
int64_t ache_v_it = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_a0)); (void)ache_v_it;
if (((ache_v_it != 0LL) && (ache_v_it != 5LL))) {
(void)(ache_u_check_die("swap index needs int:", ache_v_name));
}
int64_t ache_v_jt = ache_u_infer(({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nnext, ache_v_a0); ache_arr_get(_a0, _a1); })); (void)ache_v_jt;
if (((ache_v_jt != 0LL) && (ache_v_jt != 5LL))) {
(void)(ache_u_check_die("swap index needs int:", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "sort") == 0)) {
if ((ache_v_nargs != 1LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
(void)(ache_u_check_mutable_place(ache_v_a0, "cannot sort immutable", "invalid sort target:", ache_v_name));
(void)((ache_v_check_node = ache_v_f));
int64_t ache_v_t = ache_u_infer(ache_v_a0); (void)ache_v_t;
if (((ache_v_t != 6LL) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("sort needs an int array:", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "sort_strings") == 0)) {
if ((ache_v_nargs != 1LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
(void)(ache_u_check_mutable_place(ache_v_a0, "cannot sort_strings immutable", "invalid sort_strings target:", ache_v_name));
(void)((ache_v_check_node = ache_v_f));
int64_t ache_v_t = ache_u_infer(ache_v_a0); (void)ache_v_t;
if (((ache_v_t != 9LL) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("sort_strings needs a string array:", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "reverse") == 0)) {
if ((ache_v_nargs != 1LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
(void)(ache_u_check_mutable_place(ache_v_a0, "cannot reverse immutable", "invalid reverse target:", ache_v_name));
(void)((ache_v_check_node = ache_v_f));
int64_t ache_v_t = ache_u_infer(ache_v_a0); (void)ache_v_t;
if ((((ache_v_t != 6LL) && (ache_v_t != 9LL)) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("reverse needs an array:", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "pop") == 0)) {
if ((ache_v_nargs != 1LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
(void)(ache_u_check_mutable_place(ache_v_a0, "cannot pop from immutable", "invalid pop target:", ache_v_name));
(void)((ache_v_check_node = ache_v_f));
int64_t ache_v_t = ache_u_infer(ache_v_a0); (void)ache_v_t;
if ((((ache_v_t != 6LL) && (ache_v_t != 9LL)) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("pop needs an array:", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "remove_at") == 0)) {
if ((ache_v_nargs != 2LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
(void)(ache_u_check_mutable_place(ache_v_a0, "cannot remove_at from immutable", "invalid remove_at target:", ache_v_name));
(void)((ache_v_check_node = ache_v_f));
int64_t ache_v_t = ache_u_infer(ache_v_a0); (void)ache_v_t;
if ((((ache_v_t != 6LL) && (ache_v_t != 9LL)) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("remove_at needs an array:", ache_v_name));
}
int64_t ache_v_it = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_a0)); (void)ache_v_it;
if (((ache_v_it != 0LL) && (ache_v_it != 5LL))) {
(void)(ache_u_check_die("remove_at index needs int:", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "abs") == 0)) {
if ((ache_v_nargs != 1LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_t = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_f)); (void)ache_v_t;
if ((((ache_v_t != 0LL) && (ache_v_t != 1LL)) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("abs needs a number:", ache_v_name));
}
}
else if (((strcmp(ache_v_name, "min") == 0) || (strcmp(ache_v_name, "max") == 0))) {
if ((ache_v_nargs != 2LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
int64_t ache_v_ta = ache_u_infer(ache_v_a0); (void)ache_v_ta;
int64_t ache_v_tb = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_a0)); (void)ache_v_tb;
if (((((ache_v_ta != 0LL) && (ache_v_ta != 1LL)) && (ache_v_ta != 5LL)) || (((ache_v_tb != 0LL) && (ache_v_tb != 1LL)) && (ache_v_tb != 5LL)))) {
(void)(ache_u_check_die("needs number operands:", ache_v_name));
}
if ((((ache_v_ta != 5LL) && (ache_v_tb != 5LL)) && (ache_v_ta != ache_v_tb))) {
(void)(ache_u_check_die("needs matching number types:", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "copy") == 0)) {
if ((ache_v_nargs != 1LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_t = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_f)); (void)ache_v_t;
if ((((((ache_v_t != 6LL) && (ache_v_t != 9LL)) && (ache_v_t != 8LL)) && (ache_v_t != 3LL)) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("copy needs an array, map or string:", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "signum") == 0)) {
if ((ache_v_nargs != 1LL)) {
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_t = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_f)); (void)ache_v_t;
if ((((ache_v_t != 0LL) && (ache_v_t != 1LL)) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("signum needs a number:", ache_v_name));
}
}
else if (((((strcmp(ache_v_name, "contains") == 0) || (strcmp(ache_v_name, "index_of") == 0)) || (strcmp(ache_v_name, "last_index_of") == 0)) || (strcmp(ache_v_name, "count") == 0))) {
if ((ache_v_nargs != 2LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
int64_t ache_v_t = ache_u_infer(ache_v_a0); (void)ache_v_t;
int64_t ache_v_vt = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_a0)); (void)ache_v_vt;
int64_t ache_v_want = 3LL; (void)ache_v_want;
if ((ache_v_t == 6LL)) {
(void)((ache_v_want = 0LL));
}
if ((((((ache_v_t != 3LL) && (ache_v_t != 6LL)) && (ache_v_t != 9LL)) && (ache_v_t != 5LL)) || ((ache_v_vt != 5LL) && (ache_v_vt != ache_v_want)))) {
(void)(ache_u_check_die("argument type mismatch in call to", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "clamp") == 0)) {
if ((ache_v_nargs != 3LL)) {
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
int64_t ache_v_ta = ache_u_infer(ache_v_a0); (void)ache_v_ta;
int64_t ache_v_tb = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_a0)); (void)ache_v_tb;
int64_t ache_v_tc = ache_u_infer(({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nnext, ache_v_a0); ache_arr_get(_a0, _a1); })); (void)ache_v_tc;
if ((((((ache_v_ta != 0LL) && (ache_v_ta != 1LL)) && (ache_v_ta != 5LL)) || (((ache_v_tb != 0LL) && (ache_v_tb != 1LL)) && (ache_v_tb != 5LL))) || (((ache_v_tc != 0LL) && (ache_v_tc != 1LL)) && (ache_v_tc != 5LL)))) {
(void)(ache_u_check_die("needs number operands:", ache_v_name));
}
if ((((((ache_v_ta != 5LL) && (ache_v_tb != 5LL)) && (ache_v_ta != ache_v_tb)) || (((ache_v_ta != 5LL) && (ache_v_tc != 5LL)) && (ache_v_ta != ache_v_tc))) || (((ache_v_tb != 5LL) && (ache_v_tc != 5LL)) && (ache_v_tb != ache_v_tc)))) {
(void)(ache_u_check_die("needs matching number types:", ache_v_name));
}
}
else if ((strcmp(ache_v_name, "slice") == 0)) {
if ((ache_v_nargs != 3LL)) {
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
int64_t ache_v_t = ache_u_infer(ache_v_a0); (void)ache_v_t;
if (((((ache_v_t != 3LL) && (ache_v_t != 6LL)) && (ache_v_t != 9LL)) && (ache_v_t != 5LL))) {
(void)(ache_u_check_die("slice needs a string or array:", ache_v_name));
}
int64_t ache_v_at = ache_u_infer(ache_arr_get(ache_v_nnext, ache_v_a0)); (void)ache_v_at;
if (((ache_v_at != 0LL) && (ache_v_at != 5LL))) {
(void)(ache_u_check_die("slice bounds need int:", ache_v_name));
}
int64_t ache_v_bt = ache_u_infer(({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nnext, ache_v_a0); ache_arr_get(_a0, _a1); })); (void)ache_v_bt;
if (((ache_v_bt != 0LL) && (ache_v_bt != 5LL))) {
(void)(ache_u_check_die("slice bounds need int:", ache_v_name));
}
}
else if (ache_u_is_reserved(ache_v_name)) {
int64_t ache_v_want_n = ache_u_builtin_arity(ache_v_name); (void)ache_v_want_n;
if ((ache_v_want_n < 0LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("undefined function", ache_v_name));
}
if ((ache_v_nargs != ache_v_want_n)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_ai = 0LL; (void)ache_v_ai;
(void)((ache_v_a = ache_arr_get(ache_v_nnext, ache_v_f)));
while ((ache_v_a >= 0LL)) {
int64_t ache_v_want = ache_u_builtin_arg_ty(ache_v_name, ache_v_ai); (void)ache_v_want;
int64_t ache_v_t = ache_u_infer(ache_v_a); (void)ache_v_t;
if ((ache_v_want == -1LL)) {
if (((((((ache_v_t == 6LL) || (ache_v_t == 9LL)) || (ache_v_t == 8LL)) || (ache_v_t == 7LL)) || (ache_v_t == 10LL)) || (ache_v_t == 4LL))) {
(void)(ache_u_check_die("cannot print this type with", ache_v_name));
}
}
else if (((ache_v_t != 5LL) && (ache_v_t != ache_v_want))) {
(void)(ache_u_check_die("argument type mismatch in call to", ache_v_name));
}
(void)(({ int64_t _v = ache_v_ai; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_ai = _v; _v; }));
(void)((ache_v_a = ache_arr_get(ache_v_nnext, ache_v_a)));
}
if ((strcmp(ache_v_name, "map_set") == 0)) {
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
(void)(ache_u_check_mutable_place(ache_v_a0, "cannot map_set on immutable", "invalid map_set target:", ache_v_name));
(void)((ache_v_check_node = ache_v_f));
}
if ((strcmp(ache_v_name, "map_remove") == 0)) {
int64_t ache_v_a0 = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a0;
(void)(ache_u_check_mutable_place(ache_v_a0, "cannot map_remove on immutable", "invalid map_remove target:", ache_v_name));
}
}
else if (ache_u_is_struct(ache_v_name)) {
if (({ int64_t _a0 = ache_u_struct_arity(ache_v_name); int64_t _a1 = ache_v_nargs; (_a0 != _a1); })) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong field count for", ache_v_name));
}
int64_t ache_v_first_fi = 0LL; (void)ache_v_first_fi;
if (ache_map_has(ache_v_fld_owner_idx, ache_v_name)) {
(void)((ache_v_first_fi = ache_map_get(ache_v_fld_owner_idx, ache_v_name)));
}
int64_t ache_v_ai = 0LL; (void)ache_v_ai;
(void)((ache_v_a = ache_arr_get(ache_v_nnext, ache_v_f)));
while ((ache_v_a >= 0LL)) {
int64_t ache_v_fi = ((int64_t)((uint64_t)(ache_v_first_fi) + (uint64_t)(ache_v_ai))); (void)ache_v_fi;
if ((((ache_v_first_fi > 0LL) && ({ int64_t _a0 = ache_v_fi; int64_t _a1 = (ache_v_fld_name)->len; (_a0 < _a1); })) && ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_fld_owner, ache_v_fi)); const char* _a1 = ache_v_name; (strcmp(_a0, _a1) == 0); }))) {
int64_t ache_v_t = ache_u_infer(ache_v_a); (void)ache_v_t;
if (((ache_v_t != 5LL) && ({ int64_t _a0 = ache_v_t; int64_t _a1 = ache_arr_get(ache_v_fld_ty, ache_v_fi); (_a0 != _a1); }))) {
(void)(ache_u_check_die("field type mismatch in construction of", ache_v_name));
}
if (((ache_arr_get(ache_v_fld_ty, ache_v_fi) == 7LL) || (ache_arr_get(ache_v_fld_ty, ache_v_fi) == 10LL))) {
(void)(({ int64_t _a0 = ache_v_a; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_fld_aux, ache_v_fi)); const char* _a2 = "field type mismatch in construction of"; const char* _a3 = ache_v_name; ache_u_check_same_type_name(_a0, _a1, _a2, _a3); }));
}
}
(void)(({ int64_t _v = ache_v_ai; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_ai = _v; _v; }));
(void)((ache_v_a = ache_arr_get(ache_v_nnext, ache_v_a)));
}
}
else if (ache_u_is_enum(ache_v_name)) {
(void)(ache_u_check_die("cannot call enum type, construct a variant of", ache_v_name));
}
else {
if ((strcmp(ache_v_name, "main") == 0)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("cannot call", ache_v_name));
}
int64_t ache_v_ar = ache_u_fn_arity(ache_v_name); (void)ache_v_ar;
if ((ache_v_ar < 0LL)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("undefined function", ache_v_name));
}
if ((ache_v_ar != ache_v_nargs)) {
(void)((ache_v_check_node = ache_v_f));
(void)(ache_u_check_die("wrong argument count for", ache_v_name));
}
int64_t ache_v_fi = ache_u_fn_find(ache_v_name); (void)ache_v_fi;
int64_t ache_v_ai = 0LL; (void)ache_v_ai;
(void)((ache_v_a = ache_arr_get(ache_v_nnext, ache_v_f)));
while ((ache_v_a >= 0LL)) {
int64_t ache_v_t = ache_u_infer(ache_v_a); (void)ache_v_t;
int64_t ache_v_pt = ({ AcheArray* _a0 = ache_v_fn_params; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_fn_param_start, ache_v_fi); int64_t _a1 = ache_v_ai; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); }); (void)ache_v_pt;
if ((((ache_v_t != 5LL) && (ache_v_pt != 5LL)) && (ache_v_t != ache_v_pt))) {
(void)(ache_u_check_die("argument type mismatch in call to", ache_v_name));
}
if (((ache_v_pt == 7LL) || (ache_v_pt == 10LL))) {
(void)(({ int64_t _a0 = ache_v_a; const char* _a1 = ((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_fn_param_tnames; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_fn_param_start, ache_v_fi); int64_t _a1 = ache_v_ai; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); })); const char* _a2 = "argument type mismatch in call to"; const char* _a3 = ache_v_name; ache_u_check_same_type_name(_a0, _a1, _a2, _a3); }));
}
(void)(({ int64_t _v = ache_v_ai; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_ai = _v; _v; }));
(void)((ache_v_a = ache_arr_get(ache_v_nnext, ache_v_a)));
}
}
}
const char* ache_u_pattern_key(__attribute__((unused)) int64_t ache_v_pat) {
bool ache_v_neg = false; (void)ache_v_neg;
int64_t ache_v_lit = ache_v_pat; (void)ache_v_lit;
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_lit)), "un") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_lit)), "-") == 0))) {
(void)((ache_v_neg = true));
(void)((ache_v_lit = ache_arr_get(ache_v_nchild, ache_v_lit)));
}
const char* ache_v_text = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_lit)); (void)ache_v_text;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_lit)), "string") == 0)) {
if ((ache_index_of(ache_v_text, "\\") < 0LL)) {
return ache_strcat("string:", ({ const char* _a0 = ache_v_text; int64_t _a1 = 1LL; int64_t _a2 = ((int64_t)((uint64_t)(ache_str_len(ache_v_text)) - (uint64_t)(1LL))); ache_slice(_a0, _a1, _a2); }));
}
AcheArray* ache_v_parts = ache_arr_of(1, (int64_t)(uintptr_t)("string:")); (void)ache_v_parts;
int64_t ache_v_run = 1LL; (void)ache_v_run;
int64_t ache_v_i = 1LL; (void)ache_v_i;
while (({ int64_t _a0 = ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL))); int64_t _a1 = ache_str_len(ache_v_text); (_a0 < _a1); })) {
if (((ache_byte_at(ache_v_text, ache_v_i) == 92LL) && ({ int64_t _a0 = ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(2LL))); int64_t _a1 = ache_str_len(ache_v_text); (_a0 < _a1); }))) {
if ((ache_v_run < ache_v_i)) {
(void)(({ AcheArray* _a0 = ache_v_parts; const char* _a1 = ache_slice(ache_v_text, ache_v_run, ache_v_i); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
int64_t ache_v_e = ache_byte_at(ache_v_text, ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL)))); (void)ache_v_e;
if ((ache_v_e == 110LL)) {
(void)(ache_arr_push(ache_v_parts, (int64_t)(uintptr_t)("\n")));
}
else if ((ache_v_e == 116LL)) {
(void)(ache_arr_push(ache_v_parts, (int64_t)(uintptr_t)("\t")));
}
else if ((ache_v_e == 114LL)) {
(void)(ache_arr_push(ache_v_parts, (int64_t)(uintptr_t)("\r")));
}
else {
(void)(({ AcheArray* _a0 = ache_v_parts; const char* _a1 = ache_chr(ache_v_e); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(2LL)); ache_v_i = _v; _v; }));
(void)((ache_v_run = ache_v_i));
}
else {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
if (({ int64_t _a0 = ache_v_run; int64_t _a1 = ((int64_t)((uint64_t)(ache_str_len(ache_v_text)) - (uint64_t)(1LL))); (_a0 < _a1); })) {
(void)(({ AcheArray* _a0 = ache_v_parts; const char* _a1 = ({ const char* _a0 = ache_v_text; int64_t _a1 = ache_v_run; int64_t _a2 = ((int64_t)((uint64_t)(ache_str_len(ache_v_text)) - (uint64_t)(1LL))); ache_slice(_a0, _a1, _a2); }); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
return ache_join(ache_v_parts, "");
}
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_lit)), "int") != 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_lit)), "float") != 0))) {
return ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_lit)); const char* _a2 = ache_v_text; ache_concat(3, (const char*[]){_a0, ":", _a2}); });
}
if (((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_lit)), "int") == 0) && (ache_str_len(ache_v_text) > 2LL)) && (ache_byte_at(ache_v_text, 0LL) == 48LL)) && ((ache_byte_at(ache_v_text, 1LL) == 120LL) || (ache_byte_at(ache_v_text, 1LL) == 88LL)))) {
int64_t ache_v_i = 2LL; (void)ache_v_i;
while ((({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_str_len(ache_v_text); (_a0 < _a1); }) && ((ache_byte_at(ache_v_text, ache_v_i) == 95LL) || (ache_byte_at(ache_v_text, ache_v_i) == 48LL)))) {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
int64_t ache_v_sig = 0LL; (void)ache_v_sig;
int64_t ache_v_j = ache_v_i; (void)ache_v_j;
while (({ int64_t _a0 = ache_v_j; int64_t _a1 = ache_str_len(ache_v_text); (_a0 < _a1); })) {
if ((ache_byte_at(ache_v_text, ache_v_j) != 95LL)) {
(void)(({ int64_t _v = ache_v_sig; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_sig = _v; _v; }));
}
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
if ((ache_v_sig == 0LL)) {
return "i:0";
}
bool ache_v_min_mag = ((ache_v_neg && (ache_v_sig == 16LL)) && (ache_byte_at(ache_v_text, ache_v_i) == 56LL)); (void)ache_v_min_mag;
if (ache_v_min_mag) {
int64_t ache_v_seen = 0LL; (void)ache_v_seen;
int64_t ache_v_1_j = ache_v_i; (void)ache_v_1_j;
while ((({ int64_t _a0 = ache_v_1_j; int64_t _a1 = ache_str_len(ache_v_text); (_a0 < _a1); }) && ache_v_min_mag)) {
if ((ache_byte_at(ache_v_text, ache_v_1_j) != 95LL)) {
if (((ache_v_seen > 0LL) && (ache_byte_at(ache_v_text, ache_v_1_j) != 48LL))) {
(void)((ache_v_min_mag = false));
}
(void)(({ int64_t _v = ache_v_seen; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_seen = _v; _v; }));
}
(void)(({ int64_t _v = ache_v_1_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_1_j = _v; _v; }));
}
}
if (((ache_v_sig > 16LL) || (((ache_v_sig == 16LL) && (ache_byte_at(ache_v_text, ache_v_i) > 55LL)) && (!ache_v_min_mag)))) {
const char* ache_v_sign = ""; (void)ache_v_sign;
if (ache_v_neg) {
(void)((ache_v_sign = "-"));
}
return ({ const char* _a1 = ache_v_sign; const char* _a2 = ache_lower(ache_replace(({ const char* _a0 = ache_v_text; int64_t _a1 = ache_v_i; int64_t _a2 = ache_str_len(ache_v_text); ache_slice(_a0, _a1, _a2); }), "_", "")); ache_concat(3, (const char*[]){"i:big:", _a1, _a2}); });
}
int64_t ache_v_v = 0LL; (void)ache_v_v;
(void)((ache_v_j = ache_v_i));
while (({ int64_t _a0 = ache_v_j; int64_t _a1 = ache_str_len(ache_v_text); (_a0 < _a1); })) {
int64_t ache_v_c = ache_byte_at(ache_v_text, ache_v_j); (void)ache_v_c;
if ((ache_v_c != 95LL)) {
(void)((ache_v_v = ({ int64_t _a0 = ((int64_t)((uint64_t)(ache_v_v) * (uint64_t)(16LL))); int64_t _a1 = ache_u_hex_value(ache_v_c); ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); })));
}
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
if ((ache_v_neg && (ache_v_v < 0LL))) {
return "i:-9223372036854775808";
}
if (ache_v_neg) {
return ache_strcat("i:-", ache_str(ache_v_v));
}
return ache_strcat("i:", ache_str(ache_v_v));
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_lit)), "float") == 0)) {
double ache_v_v = ache_parse_float(ache_replace(ache_v_text, "_", "")); (void)ache_v_v;
if (ache_v_neg) {
(void)((ache_v_v = (-ache_v_v)));
}
if ((ache_v_v == 0.0)) {
return "f:0";
}
return ache_strcat("f:", ache_str_float(ache_v_v));
}
const char* ache_v_dig = ache_replace(ache_v_text, "_", ""); (void)ache_v_dig;
int64_t ache_v_dot = ache_index_of(ache_v_dig, "."); (void)ache_v_dot;
int64_t ache_v_ip_end = ache_str_len(ache_v_dig); (void)ache_v_ip_end;
if ((ache_v_dot >= 0LL)) {
(void)((ache_v_ip_end = ache_v_dot));
}
int64_t ache_v_ip = 0LL; (void)ache_v_ip;
while (((ache_v_ip < ache_v_ip_end) && (ache_byte_at(ache_v_dig, ache_v_ip) == 48LL))) {
(void)(({ int64_t _v = ache_v_ip; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_ip = _v; _v; }));
}
int64_t ache_v_fp = ache_str_len(ache_v_dig); (void)ache_v_fp;
if ((ache_v_dot >= 0LL)) {
(void)((ache_v_fp = ((int64_t)((uint64_t)(ache_v_dot) + (uint64_t)(1LL)))));
}
int64_t ache_v_fp_end = ache_str_len(ache_v_dig); (void)ache_v_fp_end;
while (((ache_v_fp_end > ache_v_fp) && (ache_byte_at(ache_v_dig, ((int64_t)((uint64_t)(ache_v_fp_end) - (uint64_t)(1LL)))) == 48LL))) {
(void)(({ int64_t _v = ache_v_fp_end; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_fp_end = _v; _v; }));
}
bool ache_v_zero = ((ache_v_ip == ache_v_ip_end) && (ache_v_fp == ache_v_fp_end)); (void)ache_v_zero;
const char* ache_v_sign = ""; (void)ache_v_sign;
if ((ache_v_neg && (!ache_v_zero))) {
(void)((ache_v_sign = "-"));
}
if (ache_v_zero) {
return "i:0";
}
return ({ const char* _a1 = ache_v_sign; const char* _a2 = ache_slice(ache_v_dig, ache_v_ip, ache_v_ip_end); ache_concat(3, (const char*[]){"i:", _a1, _a2}); });
}
void ache_u_check_int_lit(__attribute__((unused)) int64_t ache_v_idx, __attribute__((unused)) bool ache_v_neg_ok) {
const char* ache_v_text = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)); (void)ache_v_text;
bool ache_v_hex = false; (void)ache_v_hex;
int64_t ache_v_i = 0LL; (void)ache_v_i;
if ((((ache_str_len(ache_v_text) > 2LL) && (ache_byte_at(ache_v_text, 0LL) == 48LL)) && ((ache_byte_at(ache_v_text, 1LL) == 120LL) || (ache_byte_at(ache_v_text, 1LL) == 88LL)))) {
(void)((ache_v_hex = true));
(void)((ache_v_i = 2LL));
}
int64_t ache_v_v = 0LL; (void)ache_v_v;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_str_len(ache_v_text); (_a0 < _a1); })) {
int64_t ache_v_c = ache_byte_at(ache_v_text, ache_v_i); (void)ache_v_c;
if ((ache_v_c != 95LL)) {
if ((ache_v_v < 0LL)) {
(void)(ache_u_check_die("integer literal out of range:", ache_v_text));
}
if (ache_v_hex) {
int64_t ache_v_d = ache_u_hex_value(ache_v_c); (void)ache_v_d;
if (((ache_v_v > 576460752303423487LL) && (!((ache_v_neg_ok && (ache_v_v == 576460752303423488LL)) && (ache_v_d == 0LL))))) {
(void)(ache_u_check_die("integer literal out of range:", ache_v_text));
}
(void)((ache_v_v = ((int64_t)((uint64_t)(((int64_t)((uint64_t)(ache_v_v) * (uint64_t)(16LL)))) + (uint64_t)(ache_v_d)))));
}
else {
int64_t ache_v_d = ((int64_t)((uint64_t)(ache_v_c) - (uint64_t)(48LL))); (void)ache_v_d;
int64_t ache_v_lim_digit = 7LL; (void)ache_v_lim_digit;
if (ache_v_neg_ok) {
(void)((ache_v_lim_digit = 8LL));
}
if (((ache_v_v > 922337203685477580LL) || ((ache_v_v == 922337203685477580LL) && (ache_v_d > ache_v_lim_digit)))) {
(void)(ache_u_check_die("integer literal out of range:", ache_v_text));
}
(void)((ache_v_v = ((int64_t)((uint64_t)(((int64_t)((uint64_t)(ache_v_v) * (uint64_t)(10LL)))) + (uint64_t)(ache_v_d)))));
}
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
void ache_u_check_expr(__attribute__((unused)) int64_t ache_v_idx) {
(void)(({ int64_t _v = ache_v_check_depth; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_check_depth = _v; _v; }));
if ((ache_v_check_depth > 512LL)) {
(void)(({ const char* _ache_eprint_v = "error: expression nesting too deep"; fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(1LL));
}
(void)(ache_u_check_expr_inner(ache_v_idx));
(void)(({ int64_t _v = ache_v_check_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_check_depth = _v; _v; }));
}
void ache_u_check_expr_inner(__attribute__((unused)) int64_t ache_v_idx) {
(void)((ache_v_check_node = ache_v_idx));
const char* ache_v_kind = ((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_idx)); (void)ache_v_kind;
if ((strcmp(ache_v_kind, "int") == 0)) {
(void)(ache_u_check_int_lit(ache_v_idx, false));
return;
}
if ((strcmp(ache_v_kind, "float") == 0)) {
const char* ache_v_text = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)); (void)ache_v_text;
bool ache_v_nonzero = false; (void)ache_v_nonzero;
bool ache_v_in_exp = false; (void)ache_v_in_exp;
int64_t ache_v_i = 0LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_str_len(ache_v_text); (_a0 < _a1); })) {
int64_t ache_v_c = ache_byte_at(ache_v_text, ache_v_i); (void)ache_v_c;
if (((ache_v_c == 101LL) || (ache_v_c == 69LL))) {
(void)((ache_v_in_exp = true));
}
if ((((!ache_v_in_exp) && (ache_v_c >= 49LL)) && (ache_v_c <= 57LL))) {
(void)((ache_v_nonzero = true));
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
double ache_v_v = ache_parse_float(ache_replace(ache_v_text, "_", "")); (void)ache_v_v;
if ((((ache_v_v - ache_v_v) != 0.0) || ((ache_v_v == 0.0) && ache_v_nonzero))) {
(void)(ache_u_check_die("float literal out of range:", ache_v_text));
}
return;
}
if (((strcmp(ache_v_kind, "string") == 0) || (strcmp(ache_v_kind, "bool") == 0))) {
return;
}
if ((strcmp(ache_v_kind, "nil") == 0)) {
(void)(ache_u_check_die("nil is not a usable value yet:", "nil"));
return;
}
if ((strcmp(ache_v_kind, "ident") == 0)) {
if ((ache_u_lookup_mutable(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))) < 0LL)) {
(void)(ache_u_check_die("undefined name", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))));
}
return;
}
if ((strcmp(ache_v_kind, "un") == 0)) {
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)), "-") == 0) && (strcmp(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_nkind; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_idx); ache_arr_get(_a0, _a1); })), "int") == 0))) {
(void)((ache_v_check_node = ache_arr_get(ache_v_nchild, ache_v_idx)));
(void)(ache_u_check_int_lit(ache_arr_get(ache_v_nchild, ache_v_idx), true));
(void)((ache_v_check_node = ache_v_idx));
}
else {
(void)(ache_u_check_expr(ache_arr_get(ache_v_nchild, ache_v_idx)));
}
(void)((ache_v_check_node = ache_v_idx));
int64_t ache_v_t = ache_u_infer(ache_arr_get(ache_v_nchild, ache_v_idx)); (void)ache_v_t;
if ((ache_v_t != 5LL)) {
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)), "!") == 0) && (ache_v_t != 2LL))) {
(void)(ache_u_check_die("! needs a bool operand, not", "!"));
}
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)), "~") == 0) && (ache_v_t != 0LL))) {
(void)(ache_u_check_die("~ needs an int operand, not", "~"));
}
if ((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)), "-") == 0) && (ache_v_t != 0LL)) && (ache_v_t != 1LL))) {
(void)(ache_u_check_die("unary - needs a number, not", "-"));
}
}
return;
}
if ((strcmp(ache_v_kind, "try") == 0)) {
(void)(ache_u_check_expr(ache_arr_get(ache_v_nchild, ache_v_idx)));
(void)((ache_v_check_node = ache_v_idx));
(void)(ache_u_check_die("operator not supported yet:", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))));
return;
}
if ((strcmp(ache_v_kind, "field") == 0)) {
int64_t ache_v_base = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_base;
if ((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "ident") == 0) && ache_u_is_enum(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base)))) && (ache_u_lookup_mutable(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base))) < 0LL))) {
if ((({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base)); const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)); ache_u_variant_tag(_a0, _a1); }) < 0LL)) {
(void)(ache_u_check_die("unknown variant", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))));
}
if ((({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base)); const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)); ache_u_variant_payload(_a0, _a1); }) != 4LL)) {
(void)(ache_u_check_die("variant needs a payload argument:", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))));
}
}
else {
(void)(ache_u_check_expr(ache_v_base));
(void)((ache_v_check_node = ache_v_idx));
int64_t ache_v_bt = ache_u_infer(ache_v_base); (void)ache_v_bt;
if (((ache_v_bt != 7LL) && (ache_v_bt != 5LL))) {
(void)(ache_u_check_die("field access on non-struct value:", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))));
}
const char* ache_v_owner = ache_u_expr_type_name(ache_v_base); (void)ache_v_owner;
if (((strcmp(ache_v_owner, "") != 0) && (({ const char* _a0 = ache_v_owner; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)); ache_u_fld_find(_a0, _a1); }) == 0LL))) {
(void)(ache_u_check_die("struct has no field", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))));
}
}
return;
}
if ((strcmp(ache_v_kind, "match") == 0)) {
(void)(ache_u_check_expr(ache_arr_get(ache_v_nchild, ache_v_idx)));
(void)((ache_v_check_node = ache_v_idx));
int64_t ache_v_sty = ache_u_infer(ache_arr_get(ache_v_nchild, ache_v_idx)); (void)ache_v_sty;
if (((((((ache_v_sty != 0LL) && (ache_v_sty != 1LL)) && (ache_v_sty != 2LL)) && (ache_v_sty != 3LL)) && (ache_v_sty != 10LL)) && (ache_v_sty != 5LL))) {
(void)(ache_u_check_die("cannot match on this type:", "match"));
}
const char* ache_v_en = ""; (void)ache_v_en;
if ((ache_v_sty == 10LL)) {
(void)((ache_v_en = ache_u_expr_type_name(ache_arr_get(ache_v_nchild, ache_v_idx))));
}
int64_t ache_v_narms = 0LL; (void)ache_v_narms;
bool ache_v_has_wild = false; (void)ache_v_has_wild;
int64_t ache_v_arm_ty = 5LL; (void)ache_v_arm_ty;
const char* ache_v_arm_tn = ""; (void)ache_v_arm_tn;
AcheMap* ache_v_seen = ache_map_new(); (void)ache_v_seen;
int64_t ache_v_arm = ({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_idx); ache_arr_get(_a0, _a1); }); (void)ache_v_arm;
while ((ache_v_arm >= 0LL)) {
(void)(({ int64_t _v = ache_v_narms; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_narms = _v; _v; }));
int64_t ache_v_pat = ache_arr_get(ache_v_nchild, ache_v_arm); (void)ache_v_pat;
int64_t ache_v_body = ache_arr_get(ache_v_nnext, ache_v_pat); (void)ache_v_body;
(void)((ache_v_check_node = ache_v_pat));
int64_t ache_v_saved = ache_v_nsyms; (void)ache_v_saved;
bool ache_v_wild = ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "ident") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pat)), "_") == 0)); (void)ache_v_wild;
if (ache_v_wild) {
if ((ache_arr_get(ache_v_nnext, ache_v_arm) >= 0LL)) {
(void)(ache_u_check_die("wildcard arm must be last in", "match"));
}
(void)((ache_v_has_wild = true));
}
else if ((ache_v_sty == 10LL)) {
int64_t ache_v_pf = ache_v_pat; (void)ache_v_pf;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "call") == 0)) {
(void)((ache_v_pf = ache_arr_get(ache_v_nchild, ache_v_pat)));
}
(void)((ache_v_check_node = ache_v_pf));
if ((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pf)), "field") != 0) || (strcmp(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_nkind; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_pf); ache_arr_get(_a0, _a1); })), "ident") != 0)) || (!ache_u_is_enum(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_pf); ache_arr_get(_a0, _a1); })))))) {
(void)(ache_u_check_die("enum match pattern must be a variant:", "match"));
}
int64_t ache_v_base = ache_arr_get(ache_v_nchild, ache_v_pf); (void)ache_v_base;
if (((strcmp(ache_v_en, "") != 0) && ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base)); const char* _a1 = ache_v_en; (strcmp(_a0, _a1) != 0); }))) {
(void)(ache_u_check_die("pattern is a variant of a different enum:", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pf))));
}
int64_t ache_v_tag = ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base)); const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pf)); ache_u_variant_tag(_a0, _a1); }); (void)ache_v_tag;
if ((ache_v_tag < 0LL)) {
(void)(ache_u_check_die("unknown variant", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pf))));
}
if (({ AcheMap* _a0 = ache_v_seen; const char* _a1 = ache_strcat("v:", ache_str(ache_v_tag)); ache_map_has(_a0, _a1); })) {
(void)(ache_u_check_die("duplicate match arm for variant", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pf))));
}
(void)(({ AcheMap* _a0 = ache_v_seen; const char* _a1 = ache_strcat("v:", ache_str(ache_v_tag)); int64_t _a2 = 1LL; ache_map_set(_a0, _a1, _a2); }));
int64_t ache_v_pt = ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base)); const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pf)); ache_u_variant_payload(_a0, _a1); }); (void)ache_v_pt;
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "call") != 0) && (ache_v_pt != 4LL))) {
(void)(ache_u_check_die("variant takes a payload, match it with parentheses, (_) to ignore it:", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pf))));
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "call") == 0)) {
if ((ache_v_pt == 4LL)) {
(void)(ache_u_check_die("variant takes no payload, match it without parentheses:", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pf))));
}
int64_t ache_v_bind = ache_arr_get(ache_v_nnext, ache_v_pf); (void)ache_v_bind;
if ((((ache_v_bind < 0LL) || (ache_arr_get(ache_v_nnext, ache_v_bind) >= 0LL)) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_bind)), "ident") != 0))) {
(void)(ache_u_check_die("variant pattern binds exactly one name:", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pf))));
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind)), "_") != 0)) {
if (ache_u_is_reserved(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind)))) {
(void)((ache_v_check_node = ache_v_bind));
(void)(ache_u_check_die("reserved builtin name", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind))));
}
(void)(({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind)); int64_t _a1 = ache_v_pt; const char* _a2 = ""; int64_t _a3 = 0LL; ache_u_sym_add(_a0, _a1, _a2, _a3); }));
}
}
}
else {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "ident") == 0)) {
(void)(ache_u_check_die("variable patterns are not supported, use _ instead of", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pat))));
}
int64_t ache_v_lit = ache_v_pat; (void)ache_v_lit;
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_lit)), "un") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_lit)), "-") == 0))) {
(void)((ache_v_lit = ache_arr_get(ache_v_nchild, ache_v_lit)));
}
if (((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_lit)), "int") != 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_lit)), "float") != 0)) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_lit)), "string") != 0)) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_lit)), "bool") != 0))) {
(void)(ache_u_check_die("match pattern must be a literal or _ in", "match"));
}
(void)(ache_u_check_expr(ache_v_pat));
(void)((ache_v_check_node = ache_v_pat));
int64_t ache_v_pt = ache_u_infer(ache_v_pat); (void)ache_v_pt;
if (((ache_v_sty != 5LL) && (ache_v_pt != ache_v_sty))) {
(void)(ache_u_check_die("match pattern type does not match subject in", "match"));
}
const char* ache_v_key = ache_u_pattern_key(ache_v_pat); (void)ache_v_key;
if (ache_map_has(ache_v_seen, ache_v_key)) {
(void)(ache_u_check_die("duplicate match arm in", "match"));
}
(void)(ache_map_set(ache_v_seen, ache_v_key, 1LL));
}
(void)(ache_u_check_expr(ache_v_body));
(void)((ache_v_check_node = ache_v_idx));
int64_t ache_v_bt = ache_u_infer(ache_v_body); (void)ache_v_bt;
if ((ache_v_bt == 4LL)) {
(void)(ache_u_check_die("match arm cannot be void in", "match"));
}
if ((ache_v_arm_ty == 5LL)) {
(void)((ache_v_arm_ty = ache_v_bt));
(void)((ache_v_arm_tn = ache_u_expr_type_name(ache_v_body)));
}
else if (((ache_v_bt != 5LL) && (ache_v_bt != ache_v_arm_ty))) {
(void)(ache_u_check_die("match arms have different types in", "match"));
}
else if (((ache_v_bt == 7LL) || (ache_v_bt == 10LL))) {
(void)(ache_u_check_same_type_name(ache_v_body, ache_v_arm_tn, "match arms have different types in", "match"));
}
(void)(ache_u_locals_truncate(ache_v_saved));
(void)((ache_v_arm = ache_arr_get(ache_v_nnext, ache_v_arm)));
}
(void)((ache_v_check_node = ache_v_idx));
if ((ache_v_narms == 0LL)) {
(void)(ache_u_check_die("match needs at least one arm in", "match"));
}
if ((!ache_v_has_wild)) {
if (((ache_v_sty == 10LL) && (strcmp(ache_v_en, "") != 0))) {
int64_t ache_v_total = 0LL; (void)ache_v_total;
int64_t ache_v_si = ache_u_st_find(ache_v_en); (void)ache_v_si;
if ((ache_v_si > 0LL)) {
(void)((ache_v_total = ache_arr_get(ache_v_st_var_count, ache_v_si)));
}
if ((ache_v_narms < ache_v_total)) {
(void)(ache_u_check_die("match is not exhaustive, missing variants of", ache_v_en));
}
}
else if (((ache_v_sty != 5LL) && (!((ache_v_sty == 2LL) && (ache_v_narms == 2LL))))) {
(void)(ache_u_check_die("match is not exhaustive, add a _ arm in", "match"));
}
}
return;
}
if ((strcmp(ache_v_kind, "index") == 0)) {
(void)(ache_u_check_expr(ache_arr_get(ache_v_nchild, ache_v_idx)));
(void)(ache_u_check_expr(({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_idx); ache_arr_get(_a0, _a1); })));
(void)((ache_v_check_node = ache_v_idx));
int64_t ache_v_bt = ache_u_infer(ache_arr_get(ache_v_nchild, ache_v_idx)); (void)ache_v_bt;
int64_t ache_v_it = ache_u_infer(({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_idx); ache_arr_get(_a0, _a1); })); (void)ache_v_it;
if ((((ache_v_bt != 6LL) && (ache_v_bt != 9LL)) && (ache_v_bt != 5LL))) {
(void)(ache_u_check_die("indexing non-array", "[]"));
}
if (((ache_v_it != 0LL) && (ache_v_it != 5LL))) {
(void)(ache_u_check_die("array index must be int", "[]"));
}
return;
}
if ((strcmp(ache_v_kind, "array") == 0)) {
int64_t ache_v_elem_ty = 5LL; (void)ache_v_elem_ty;
int64_t ache_v_c = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_c;
while ((ache_v_c >= 0LL)) {
(void)(ache_u_check_expr(ache_v_c));
int64_t ache_v_t = ache_u_infer(ache_v_c); (void)ache_v_t;
if ((ache_v_elem_ty == 5LL)) {
(void)((ache_v_elem_ty = ache_v_t));
}
if (((((ache_v_t != 0LL) && (ache_v_t != 3LL)) && (ache_v_t != 5LL)) || (((ache_v_elem_ty != 5LL) && (ache_v_t != 5LL)) && (ache_v_t != ache_v_elem_ty)))) {
(void)((ache_v_check_node = ache_v_c));
(void)(ache_u_check_die("array elements must be all int or all string", "[]"));
}
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
return;
}
if ((strcmp(ache_v_kind, "bin") == 0)) {
int64_t ache_v_a = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_a;
int64_t ache_v_b = ache_arr_get(ache_v_nnext, ache_v_a); (void)ache_v_b;
const char* ache_v_op = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)); (void)ache_v_op;
if (ache_u_is_assign_op(ache_v_op)) {
(void)((ache_v_check_node = ache_v_a));
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "ident") == 0)) {
int64_t ache_v_m = ache_u_lookup_mutable(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a))); (void)ache_v_m;
if ((ache_v_m < 0LL)) {
(void)(ache_u_check_die("undefined name", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a))));
}
if ((ache_v_m == 0LL)) {
(void)(ache_u_check_die("cannot assign to immutable", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a))));
}
}
else if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "field") == 0) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "index") == 0))) {
int64_t ache_v_base = ache_arr_get(ache_v_nchild, ache_v_a); (void)ache_v_base;
while (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "field") == 0) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "index") == 0))) {
(void)((ache_v_base = ache_arr_get(ache_v_nchild, ache_v_base)));
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "ident") != 0)) {
(void)(ache_u_check_die("invalid assignment target", ache_v_op));
}
(void)((ache_v_check_node = ache_v_base));
int64_t ache_v_m = ache_u_lookup_mutable(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base))); (void)ache_v_m;
if ((ache_v_m < 0LL)) {
(void)(ache_u_check_die("undefined name", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base))));
}
if ((ache_v_m == 0LL)) {
(void)(ache_u_check_die("cannot assign through immutable", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base))));
}
(void)(ache_u_check_expr(ache_v_a));
}
else {
(void)(ache_u_check_die("invalid assignment target", ache_v_op));
}
(void)(ache_u_check_expr(ache_v_b));
(void)((ache_v_check_node = ache_v_idx));
int64_t ache_v_ta = ache_u_infer(ache_v_a); (void)ache_v_ta;
int64_t ache_v_tb = ache_u_infer(ache_v_b); (void)ache_v_tb;
bool ache_v_promotes = ((((((strcmp(ache_v_op, "+=") == 0) || (strcmp(ache_v_op, "-=") == 0)) || (strcmp(ache_v_op, "*=") == 0)) || (strcmp(ache_v_op, "/=") == 0)) && (ache_v_ta == 1LL)) && (ache_v_tb == 0LL)); (void)ache_v_promotes;
if (((((ache_v_ta != 5LL) && (ache_v_tb != 5LL)) && (ache_v_ta != ache_v_tb)) && (!ache_v_promotes))) {
(void)(ache_u_check_die("assignment type mismatch with", ache_v_op));
}
if ((((((ache_str_len(ache_v_op) > 1LL) && (ache_v_ta != 5LL)) && (ache_v_ta != 0LL)) && (ache_v_ta != 1LL)) && (ache_v_ta != 3LL))) {
(void)(ache_u_check_die("compound assignment needs a number or string with", ache_v_op));
}
if ((((ache_str_len(ache_v_op) > 1LL) && (strcmp(ache_v_op, "+=") != 0)) && (ache_v_ta == 3LL))) {
(void)(ache_u_check_die("only += works on strings, not", ache_v_op));
}
if (((((((((strcmp(ache_v_op, "%=") == 0) || (strcmp(ache_v_op, "&=") == 0)) || (strcmp(ache_v_op, "|=") == 0)) || (strcmp(ache_v_op, "^=") == 0)) || (strcmp(ache_v_op, "<<=") == 0)) || (strcmp(ache_v_op, ">>=") == 0)) && (ache_v_ta != 5LL)) && (ache_v_ta != 0LL))) {
(void)(ache_u_check_die("operator needs int operands:", ache_v_op));
}
if ((((strcmp(ache_v_op, "=") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "ident") == 0)) && ache_u_expr_aliases_immutable(ache_v_b, " "))) {
(void)((ache_v_check_node = ache_v_a));
(void)(ache_u_check_die("cannot assign a mutable alias of an immutable value to", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a))));
}
if (((ache_v_ta == 7LL) || (ache_v_ta == 10LL))) {
(void)(({ int64_t _a0 = ache_v_b; const char* _a1 = ache_u_expr_type_name(ache_v_a); const char* _a2 = "assignment type mismatch with"; const char* _a3 = ache_v_op; ache_u_check_same_type_name(_a0, _a1, _a2, _a3); }));
}
}
else {
if ((strcmp(ache_v_op, "..") == 0)) {
if ((ache_v_range_ok == 0LL)) {
(void)(ache_u_check_die("range outside for:", ache_v_op));
}
(void)((ache_v_range_ok = 0LL));
}
(void)(ache_u_check_expr(ache_v_a));
(void)(ache_u_check_expr(ache_v_b));
(void)((ache_v_check_node = ache_v_idx));
int64_t ache_v_ta = ache_u_infer(ache_v_a); (void)ache_v_ta;
int64_t ache_v_tb = ache_u_infer(ache_v_b); (void)ache_v_tb;
bool ache_v_known = ((ache_v_ta != 5LL) && (ache_v_tb != 5LL)); (void)ache_v_known;
bool ache_v_numeric = (((ache_v_ta == 0LL) || (ache_v_ta == 1LL)) && ((ache_v_tb == 0LL) || (ache_v_tb == 1LL))); (void)ache_v_numeric;
if (ache_v_known) {
if (((strcmp(ache_v_op, "&&") == 0) || (strcmp(ache_v_op, "||") == 0))) {
if (((ache_v_ta != 2LL) || (ache_v_tb != 2LL))) {
(void)(ache_u_check_die("logical operator needs bool operands:", ache_v_op));
}
}
else if (((strcmp(ache_v_op, "==") == 0) || (strcmp(ache_v_op, "!=") == 0))) {
if ((ache_v_ta != ache_v_tb)) {
(void)(ache_u_check_die("comparing different types with", ache_v_op));
}
if ((((((ache_v_ta == 7LL) || (ache_v_ta == 6LL)) || (ache_v_ta == 9LL)) || (ache_v_ta == 8LL)) || (ache_v_ta == 4LL))) {
(void)(ache_u_check_die("values of this type cannot be compared with", ache_v_op));
}
if ((ache_v_ta == 10LL)) {
(void)((ache_v_check_node = ache_v_b));
(void)(({ int64_t _a0 = ache_v_b; const char* _a1 = ache_u_expr_type_name(ache_v_a); const char* _a2 = "comparing different enum types with"; const char* _a3 = ache_v_op; ache_u_check_same_type_name(_a0, _a1, _a2, _a3); }));
}
}
else if (((((strcmp(ache_v_op, "<") == 0) || (strcmp(ache_v_op, ">") == 0)) || (strcmp(ache_v_op, "<=") == 0)) || (strcmp(ache_v_op, ">=") == 0))) {
if ((!ache_v_numeric)) {
(void)(ache_u_check_die("ordering needs number operands:", ache_v_op));
}
}
else if ((((strcmp(ache_v_op, "<<") == 0) || (strcmp(ache_v_op, ">>") == 0)) || (strcmp(ache_v_op, "..") == 0))) {
if (((ache_v_ta != 0LL) || (ache_v_tb != 0LL))) {
(void)(ache_u_check_die("operator needs int operands:", ache_v_op));
}
}
else if (((((strcmp(ache_v_op, "&") == 0) || (strcmp(ache_v_op, "|") == 0)) || (strcmp(ache_v_op, "^") == 0)) || (strcmp(ache_v_op, "%") == 0))) {
if (((ache_v_ta != 0LL) || (ache_v_tb != 0LL))) {
(void)(ache_u_check_die("operator needs int operands:", ache_v_op));
}
}
else if ((strcmp(ache_v_op, "+") == 0)) {
if ((!(((ache_v_ta == 3LL) && (ache_v_tb == 3LL)) || ache_v_numeric))) {
(void)(ache_u_check_die("cannot add these types with", ache_v_op));
}
}
else if ((((strcmp(ache_v_op, "-") == 0) || (strcmp(ache_v_op, "*") == 0)) || (strcmp(ache_v_op, "/") == 0))) {
if ((!ache_v_numeric)) {
(void)(ache_u_check_die("arithmetic needs number operands:", ache_v_op));
}
}
}
}
return;
}
if ((strcmp(ache_v_kind, "lambda") == 0)) {
(void)(ache_u_check_die("lambda not supported yet:", "lambda"));
return;
}
if ((strcmp(ache_v_kind, "call") == 0)) {
(void)(ache_u_check_call(ache_v_idx));
return;
}
(void)(({ const char* _ache_eprint_v = ({ const char* _a1 = ache_v_kind; const char* _a3 = ache_u_esc(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))); ache_concat(5, (const char*[]){"codegen error: unsupported expression (", _a1, " ", _a3, ")"}); }); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(1LL));
}
bool ache_u_is_lit_bool(__attribute__((unused)) int64_t ache_v_idx, __attribute__((unused)) const char* ache_v_want) {
return (((ache_v_idx >= 0LL) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_idx)), "bool") == 0)) && ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)); const char* _a1 = ache_v_want; (strcmp(_a0, _a1) == 0); }));
}
bool ache_u_has_own_break(__attribute__((unused)) int64_t ache_v_idx) {
int64_t ache_v_c = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_c;
while ((ache_v_c >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "break") == 0)) {
return true;
}
if ((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "while") != 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "for") != 0)) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "lambda") != 0))) {
if (ache_u_has_own_break(ache_v_c)) {
return true;
}
}
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
return false;
}
bool ache_u_stmt_returns(__attribute__((unused)) int64_t ache_v_idx) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_idx)), "return") == 0)) {
return true;
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_idx)), "expr") == 0)) {
int64_t ache_v_call = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_call;
if (((ache_v_call >= 0LL) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_call)), "call") == 0))) {
int64_t ache_v_callee = ache_arr_get(ache_v_nchild, ache_v_call); (void)ache_v_callee;
if ((((ache_v_callee >= 0LL) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_callee)), "ident") == 0)) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_callee)), "exit") == 0))) {
return true;
}
}
return false;
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_idx)), "while") == 0)) {
return (ache_u_is_lit_bool(ache_u_child_at(ache_v_idx, 0LL), "true") && (!ache_u_has_own_break(ache_u_child_at(ache_v_idx, 1LL))));
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_idx)), "if") == 0)) {
int64_t ache_v_els = ache_u_child_at(ache_v_idx, 2LL); (void)ache_v_els;
bool ache_v_then_ok = ache_u_block_returns(ache_u_child_at(ache_v_idx, 1LL)); (void)ache_v_then_ok;
if (ache_u_is_lit_bool(ache_u_child_at(ache_v_idx, 0LL), "true")) {
return ache_v_then_ok;
}
if ((ache_v_els < 0LL)) {
return false;
}
bool ache_v_else_ok = false; (void)ache_v_else_ok;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_els)), "if") == 0)) {
(void)((ache_v_else_ok = ache_u_stmt_returns(ache_v_els)));
}
else {
(void)((ache_v_else_ok = ache_u_block_returns(ache_v_els)));
}
if (ache_u_is_lit_bool(ache_u_child_at(ache_v_idx, 0LL), "false")) {
return ache_v_else_ok;
}
return (ache_v_then_ok && ache_v_else_ok);
}
return false;
}
bool ache_u_block_returns(__attribute__((unused)) int64_t ache_v_idx) {
int64_t ache_v_c = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_c;
while ((ache_v_c >= 0LL)) {
if (ache_u_stmt_returns(ache_v_c)) {
return true;
}
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
return false;
}
void ache_u_init_scope_push(__attribute__((unused)) const char* ache_v_name) {
(void)(({ int64_t _v = ache_v_init_nscope; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_init_nscope = _v; _v; }));
if (({ int64_t _a0 = ache_v_init_nscope; int64_t _a1 = (ache_v_init_scope)->len; (_a0 == _a1); })) {
(void)(ache_arr_push(ache_v_init_scope, (int64_t)(uintptr_t)(ache_v_name)));
}
else {
(void)(({ AcheArray* _a = ache_v_init_scope; int64_t _i = ache_v_init_nscope; int64_t _v = (int64_t)(uintptr_t)(ache_v_name); ache_arr_set(_a, _i, _v); (const char*)(uintptr_t)_v; }));
}
}
bool ache_u_init_in_scope(__attribute__((unused)) const char* ache_v_name) {
int64_t ache_v_i = ((int64_t)((uint64_t)(ache_v_init_frame_base) + (uint64_t)(1LL))); (void)ache_v_i;
while ((ache_v_i <= ache_v_init_nscope)) {
if (({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_init_scope, ache_v_i)); const char* _a1 = ache_v_name; (strcmp(_a0, _a1) == 0); })) {
return true;
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
return false;
}
void ache_u_init_walk_fn(__attribute__((unused)) int64_t ache_v_2_fn_idx) {
int64_t ache_v_i = 1LL; (void)ache_v_i;
while ((ache_v_i <= ache_v_init_nvisited)) {
if (({ int64_t _a0 = ache_arr_get(ache_v_init_visited, ache_v_i); int64_t _a1 = ache_v_2_fn_idx; (_a0 == _a1); })) {
return;
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
(void)(({ int64_t _v = ache_v_init_nvisited; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_init_nvisited = _v; _v; }));
if (({ int64_t _a0 = ache_v_init_nvisited; int64_t _a1 = (ache_v_init_visited)->len; (_a0 == _a1); })) {
(void)(ache_arr_push(ache_v_init_visited, (int64_t)(uintptr_t)(ache_v_2_fn_idx)));
}
else {
(void)(({ AcheArray* _a = ache_v_init_visited; int64_t _i = ache_v_init_nvisited; int64_t _v = (int64_t)(uintptr_t)(ache_v_2_fn_idx); ache_arr_set(_a, _i, _v); _v; }));
}
int64_t ache_v_saved = ache_v_init_nscope; (void)ache_v_saved;
int64_t ache_v_saved_base = ache_v_init_frame_base; (void)ache_v_saved_base;
(void)((ache_v_init_frame_base = ache_v_saved));
int64_t ache_v_p = ache_arr_get(ache_v_nchild, ache_v_2_fn_idx); (void)ache_v_p;
while ((ache_v_p >= 0LL)) {
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_p)), "param") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)), "->") != 0))) {
(void)(ache_u_init_scope_push(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p))));
}
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
(void)((ache_v_p = ache_arr_get(ache_v_nchild, ache_v_2_fn_idx)));
while ((ache_v_p >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_p)), "block") == 0)) {
(void)(ache_u_init_walk(ache_v_p));
}
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
(void)((ache_v_init_nscope = ache_v_saved));
(void)((ache_v_init_frame_base = ache_v_saved_base));
}
void ache_u_init_walk(__attribute__((unused)) int64_t ache_v_idx) {
if ((ache_v_idx < 0LL)) {
return;
}
(void)(({ int64_t _v = ache_v_init_depth; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_init_depth = _v; _v; }));
if ((ache_v_init_depth > 4096LL)) {
(void)(({ const char* _ache_eprint_v = "error: expression nesting too deep"; fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(1LL));
}
const char* ache_v_kind = ((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_idx)); (void)ache_v_kind;
if ((strcmp(ache_v_kind, "ident") == 0)) {
int64_t ache_v_gi = ache_u_global_find(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))); (void)ache_v_gi;
if ((((ache_v_gi >= ache_v_init_current) && (ache_v_gi > 0LL)) && (!ache_u_init_in_scope(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)))))) {
(void)((ache_v_check_node = ache_v_idx));
(void)(ache_u_check_die("global used before initialization", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))));
}
}
else if ((strcmp(ache_v_kind, "call") == 0)) {
int64_t ache_v_f = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_f;
int64_t ache_v_a = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a;
while ((ache_v_a >= 0LL)) {
(void)(ache_u_init_walk(ache_v_a));
(void)((ache_v_a = ache_arr_get(ache_v_nnext, ache_v_a)));
}
if ((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_f)), "ident") == 0) && (!ache_u_is_reserved(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f))))) && (!ache_u_is_struct(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)))))) {
int64_t ache_v_fi = ache_u_fn_find(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f))); (void)ache_v_fi;
if ((ache_v_fi > 0LL)) {
(void)(ache_u_init_walk_fn(ache_arr_get(ache_v_fn_node, ache_v_fi)));
}
}
else if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_f)), "ident") != 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_f)), "field") != 0))) {
(void)(ache_u_init_walk(ache_v_f));
}
}
else if ((strcmp(ache_v_kind, "field") == 0)) {
(void)(ache_u_init_walk(ache_arr_get(ache_v_nchild, ache_v_idx)));
}
else if ((strcmp(ache_v_kind, "match") == 0)) {
(void)(ache_u_init_walk(ache_arr_get(ache_v_nchild, ache_v_idx)));
int64_t ache_v_arm = ({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_idx); ache_arr_get(_a0, _a1); }); (void)ache_v_arm;
while ((ache_v_arm >= 0LL)) {
int64_t ache_v_pat = ache_arr_get(ache_v_nchild, ache_v_arm); (void)ache_v_pat;
int64_t ache_v_saved = ache_v_init_nscope; (void)ache_v_saved;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "call") == 0)) {
int64_t ache_v_bind = ({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_pat); ache_arr_get(_a0, _a1); }); (void)ache_v_bind;
if ((((ache_v_bind >= 0LL) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_bind)), "ident") == 0)) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind)), "_") != 0))) {
(void)(ache_u_init_scope_push(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind))));
}
}
(void)(ache_u_init_walk(ache_arr_get(ache_v_nnext, ache_v_pat)));
(void)((ache_v_init_nscope = ache_v_saved));
(void)((ache_v_arm = ache_arr_get(ache_v_nnext, ache_v_arm)));
}
}
else if ((strcmp(ache_v_kind, "let") == 0)) {
(void)(ache_u_init_walk(ache_arr_get(ache_v_nchild, ache_v_idx)));
(void)(ache_u_init_scope_push(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))));
}
else if ((strcmp(ache_v_kind, "block") == 0)) {
int64_t ache_v_saved = ache_v_init_nscope; (void)ache_v_saved;
int64_t ache_v_c = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_c;
while ((ache_v_c >= 0LL)) {
(void)(ache_u_init_walk(ache_v_c));
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
(void)((ache_v_init_nscope = ache_v_saved));
}
else if ((strcmp(ache_v_kind, "for") == 0)) {
int64_t ache_v_saved = ache_v_init_nscope; (void)ache_v_saved;
(void)(ache_u_init_walk(ache_u_child_at(ache_v_idx, 0LL)));
(void)(ache_u_init_scope_push(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))));
(void)(ache_u_init_walk(ache_u_child_at(ache_v_idx, 1LL)));
(void)((ache_v_init_nscope = ache_v_saved));
}
else if ((strcmp(ache_v_kind, "lambda") == 0)) {
}
else if (((((((((strcmp(ache_v_kind, "param") == 0) || (strcmp(ache_v_kind, "int") == 0)) || (strcmp(ache_v_kind, "float") == 0)) || (strcmp(ache_v_kind, "string") == 0)) || (strcmp(ache_v_kind, "bool") == 0)) || (strcmp(ache_v_kind, "nil") == 0)) || (strcmp(ache_v_kind, "break") == 0)) || (strcmp(ache_v_kind, "continue") == 0))) {
}
else {
int64_t ache_v_c = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_c;
while ((ache_v_c >= 0LL)) {
(void)(ache_u_init_walk(ache_v_c));
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
}
(void)(({ int64_t _v = ache_v_init_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_init_depth = _v; _v; }));
}
void ache_u_check_global_init_reach(__attribute__((unused)) int64_t ache_v_init, __attribute__((unused)) int64_t ache_v_gi) {
(void)((ache_v_init_current = ache_v_gi));
(void)((ache_v_init_depth = 0LL));
(void)((ache_v_init_nvisited = 0LL));
(void)((ache_v_init_nscope = 0LL));
(void)((ache_v_init_frame_base = 0LL));
(void)(ache_u_init_walk(ache_v_init));
}
void ache_u_check_program(__attribute__((unused)) int64_t ache_v_prog) {
(void)((ache_v_globals_visible = 0LL));
(void)(ache_u_infer_gen_bump());
(void)(ache_u_locals_truncate(0LL));
int64_t ache_v_c = ache_arr_get(ache_v_nchild, ache_v_prog); (void)ache_v_c;
while ((ache_v_c >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "let") == 0)) {
if ((ache_u_global_find(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))) > 0LL)) {
(void)((ache_v_check_node = ache_v_c));
(void)(ache_u_check_die("duplicate global", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
(void)(({ AcheArray* _a0 = ache_v_g_name; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(ache_arr_push(ache_v_g_ty, (int64_t)(uintptr_t)(5LL)));
(void)(({ AcheArray* _a0 = ache_v_g_mut; int64_t _a1 = ache_arr_get(ache_v_nflag, ache_v_c); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
const char* ache_v_tname = ""; (void)ache_v_tname;
int64_t ache_v_init = ache_arr_get(ache_v_nchild, ache_v_c); (void)ache_v_init;
if ((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_init)), "call") == 0) && (strcmp(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_nkind; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_init); ache_arr_get(_a0, _a1); })), "ident") == 0)) && ache_u_is_struct(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_init); ache_arr_get(_a0, _a1); }))))) {
(void)((ache_v_tname = ((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_init); ache_arr_get(_a0, _a1); }))));
}
else if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_init)), "field") == 0) || ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_init)), "call") == 0) && (strcmp(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_nkind; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_init); ache_arr_get(_a0, _a1); })), "field") == 0)))) {
int64_t ache_v_base = ache_arr_get(ache_v_nchild, ache_v_init); (void)ache_v_base;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_init)), "call") == 0)) {
(void)((ache_v_base = ({ AcheArray* _a0 = ache_v_nchild; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_init); ache_arr_get(_a0, _a1); })));
}
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "ident") == 0) && ache_u_is_enum(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base))))) {
(void)((ache_v_tname = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base))));
}
}
(void)(ache_arr_push(ache_v_g_tname, (int64_t)(uintptr_t)(ache_v_tname)));
(void)(({ AcheMap* _a0 = ache_v_g_idx; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)); int64_t _a2 = ((int64_t)((uint64_t)((ache_v_g_name)->len) - (uint64_t)(1LL))); ache_map_set(_a0, _a1, _a2); }));
}
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
(void)(ache_u_infer_gen_bump());
(void)((ache_v_c = ache_arr_get(ache_v_nchild, ache_v_prog)));
while ((ache_v_c >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "use") == 0)) {
(void)((ache_v_check_node = ache_arr_get(ache_v_nchild, ache_v_c)));
(void)(ache_u_check_die("unknown module", ((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_c); ache_arr_get(_a0, _a1); }))));
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "struct") == 0)) {
int64_t ache_v_p = ache_arr_get(ache_v_nchild, ache_v_c); (void)ache_v_p;
while ((ache_v_p >= 0LL)) {
if ((ache_u_type_of_name(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))) == 5LL)) {
(void)((ache_v_check_node = ache_arr_get(ache_v_nchild, ache_v_p)));
(void)(ache_u_check_die("unknown type", ((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))));
}
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "enum") == 0)) {
int64_t ache_v_p = ache_arr_get(ache_v_nchild, ache_v_c); (void)ache_v_p;
while ((ache_v_p >= 0LL)) {
if ((ache_arr_get(ache_v_nchild, ache_v_p) >= 0LL)) {
int64_t ache_v_pt = ache_u_type_of_name(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))); (void)ache_v_pt;
if ((ache_v_pt == 5LL)) {
(void)((ache_v_check_node = ache_arr_get(ache_v_nchild, ache_v_p)));
(void)(ache_u_check_die("unknown type", ((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))));
}
if (((ache_v_pt == 7LL) || (ache_v_pt == 10LL))) {
(void)((ache_v_check_node = ache_arr_get(ache_v_nchild, ache_v_p)));
(void)(ache_u_check_die("enum payload must be int, float, bool or string, not", ((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))));
}
}
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
}
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
int64_t ache_v_mains = 0LL; (void)ache_v_mains;
(void)((ache_v_c = ache_arr_get(ache_v_nchild, ache_v_prog)));
while ((ache_v_c >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "fn") == 0)) {
(void)((ache_v_check_node = ache_v_c));
if ((ache_u_fn_arity(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))) >= 0LL)) {
(void)(ache_u_check_die("duplicate function", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
if (ache_u_is_reserved(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)))) {
(void)(ache_u_check_die("reserved builtin name", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
if ((ache_u_is_struct(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))) || ache_u_is_enum(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))))) {
(void)(ache_u_check_die("function name collides with type", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
int64_t ache_v_ar = 0LL; (void)ache_v_ar;
int64_t ache_v_ret = 4LL; (void)ache_v_ret;
const char* ache_v_ret_name = ""; (void)ache_v_ret_name;
(void)(({ AcheArray* _a0 = ache_v_fn_param_start; int64_t _a1 = (ache_v_fn_params)->len; ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
AcheMap* ache_v_seen_params = ache_map_new(); (void)ache_v_seen_params;
int64_t ache_v_p = ache_arr_get(ache_v_nchild, ache_v_c); (void)ache_v_p;
while ((ache_v_p >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_p)), "param") == 0)) {
if ((ache_arr_get(ache_v_nchild, ache_v_p) < 0LL)) {
(void)((ache_v_check_node = ache_v_p));
(void)(ache_u_check_die("parameter needs a type:", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p))));
}
if ((ache_u_type_of_name(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))) == 5LL)) {
(void)((ache_v_check_node = ache_arr_get(ache_v_nchild, ache_v_p)));
(void)(ache_u_check_die("unknown type", ((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))));
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)), "->") == 0)) {
(void)((ache_v_ret = ache_u_type_of_name(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); })))));
(void)((ache_v_ret_name = ((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))));
}
else {
if (({ AcheMap* _a0 = ache_v_seen_params; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); ache_map_has(_a0, _a1); })) {
(void)((ache_v_check_node = ache_v_p));
(void)(ache_u_check_die("duplicate parameter", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p))));
}
(void)(({ AcheMap* _a0 = ache_v_seen_params; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); int64_t _a2 = 1LL; ache_map_set(_a0, _a1, _a2); }));
int64_t ache_v_pt = 5LL; (void)ache_v_pt;
const char* ache_v_ptname = ""; (void)ache_v_ptname;
if ((ache_arr_get(ache_v_nchild, ache_v_p) >= 0LL)) {
(void)((ache_v_pt = ache_u_type_of_name(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); })))));
(void)((ache_v_ptname = ((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))));
}
(void)(ache_arr_push(ache_v_fn_params, (int64_t)(uintptr_t)(ache_v_pt)));
(void)(ache_arr_push(ache_v_fn_param_tnames, (int64_t)(uintptr_t)(ache_v_ptname)));
(void)(({ int64_t _v = ache_v_ar; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_ar = _v; _v; }));
}
}
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
if ((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)), "main") == 0) && (ache_v_ret != 4LL)) && (ache_v_ret != 0LL))) {
(void)((ache_v_check_node = ache_v_c));
(void)(ache_u_check_die("main must return int or nothing, not", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
(void)(({ AcheArray* _a0 = ache_v_fn_name; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(ache_arr_push(ache_v_fn_arity_tab, (int64_t)(uintptr_t)(ache_v_ar)));
(void)(ache_arr_push(ache_v_fn_ret, (int64_t)(uintptr_t)(ache_v_ret)));
(void)(ache_arr_push(ache_v_fn_ret_name, (int64_t)(uintptr_t)(ache_v_ret_name)));
(void)(ache_arr_push(ache_v_fn_node, (int64_t)(uintptr_t)(ache_v_c)));
(void)(({ AcheMap* _a0 = ache_v_fn_idx; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)); int64_t _a2 = ((int64_t)((uint64_t)((ache_v_fn_name)->len) - (uint64_t)(1LL))); ache_map_set(_a0, _a1, _a2); }));
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)), "main") == 0)) {
(void)(({ int64_t _v = ache_v_mains; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_mains = _v; _v; }));
if ((ache_v_ar != 0LL)) {
(void)((ache_v_check_node = ache_v_c));
(void)(ache_u_check_die("main takes no arguments", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
}
}
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
(void)(ache_u_infer_gen_bump());
if ((ache_v_mains != 1LL)) {
(void)(({ const char* _ache_eprint_v = "error: program needs exactly one main"; fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(1LL));
}
int64_t ache_v_gi = 1LL; (void)ache_v_gi;
(void)((ache_v_c = ache_arr_get(ache_v_nchild, ache_v_prog)));
while ((ache_v_c >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "let") == 0)) {
(void)((ache_v_check_node = ache_v_c));
if (ache_u_is_reserved(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c)))) {
(void)(ache_u_check_die("reserved builtin name", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
if ((ache_u_is_struct(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))) || ache_u_is_enum(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))))) {
(void)(ache_u_check_die("global name collides with type", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
if ((ache_u_fn_arity(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))) >= 0LL)) {
(void)(ache_u_check_die("global name collides with function", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
(void)(ache_u_locals_truncate(0LL));
(void)((ache_v_globals_visible = ((int64_t)((uint64_t)(ache_v_gi) - (uint64_t)(1LL)))));
(void)(ache_u_infer_gen_bump());
(void)(ache_u_check_expr(ache_arr_get(ache_v_nchild, ache_v_c)));
if ((ache_u_infer(ache_arr_get(ache_v_nchild, ache_v_c)) == 4LL)) {
(void)((ache_v_check_node = ache_v_c));
(void)(ache_u_check_die("cannot bind a void value to", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
if (((ache_arr_get(ache_v_nflag, ache_v_c) == 1LL) && ache_u_expr_aliases_immutable(ache_arr_get(ache_v_nchild, ache_v_c), " "))) {
(void)((ache_v_check_node = ache_v_c));
(void)(ache_u_check_die("cannot bind a mutable alias of an immutable value to", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
(void)(({ int64_t _a0 = ache_arr_get(ache_v_nchild, ache_v_c); int64_t _a1 = ache_v_gi; ache_u_check_global_init_reach(_a0, _a1); }));
(void)(({ AcheArray* _a = ache_v_g_ty; int64_t _i = ache_v_gi; int64_t _v = (int64_t)(uintptr_t)(ache_u_infer(ache_arr_get(ache_v_nchild, ache_v_c))); ache_arr_set(_a, _i, _v); _v; }));
const char* ache_v_tn = ache_u_expr_type_name(ache_arr_get(ache_v_nchild, ache_v_c)); (void)ache_v_tn;
if ((strcmp(ache_v_tn, "") != 0)) {
(void)(({ AcheArray* _a = ache_v_g_tname; int64_t _i = ache_v_gi; int64_t _v = (int64_t)(uintptr_t)(ache_v_tn); ache_arr_set(_a, _i, _v); (const char*)(uintptr_t)_v; }));
}
(void)(ache_u_infer_gen_bump());
(void)(({ int64_t _v = ache_v_gi; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_gi = _v; _v; }));
}
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
(void)((ache_v_c = ache_arr_get(ache_v_nchild, ache_v_prog)));
while ((ache_v_c >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_c)), "fn") == 0)) {
(void)(ache_u_locals_truncate(0LL));
(void)((ache_v_globals_visible = ((int64_t)((uint64_t)((ache_v_g_name)->len) - (uint64_t)(1LL)))));
(void)(ache_u_infer_gen_bump());
(void)((ache_v_cur_ret_ty = 5LL));
(void)((ache_v_cur_ret_name = ""));
int64_t ache_v_fi = ache_u_fn_find(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))); (void)ache_v_fi;
if ((ache_v_fi > 0LL)) {
(void)((ache_v_cur_ret_ty = ache_arr_get(ache_v_fn_ret, ache_v_fi)));
(void)((ache_v_cur_ret_name = ((const char*)(uintptr_t)ache_arr_get(ache_v_fn_ret_name, ache_v_fi))));
}
int64_t ache_v_p = ache_arr_get(ache_v_nchild, ache_v_c); (void)ache_v_p;
while ((ache_v_p >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_p)), "block") == 0)) {
(void)(ache_u_check_block(ache_v_p));
if ((((ache_v_cur_ret_ty != 4LL) && (ache_v_cur_ret_ty != 5LL)) && (!ache_u_block_returns(ache_v_p)))) {
(void)((ache_v_check_node = ache_v_c));
(void)(ache_u_check_die("function may finish without returning a value:", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_c))));
}
}
else if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_p)), "param") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)), "->") != 0))) {
if (ache_u_is_reserved(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)))) {
(void)((ache_v_check_node = ache_v_p));
(void)(ache_u_check_die("reserved builtin name", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p))));
}
int64_t ache_v_pt = 5LL; (void)ache_v_pt;
const char* ache_v_tname = ""; (void)ache_v_tname;
if ((ache_arr_get(ache_v_nchild, ache_v_p) >= 0LL)) {
(void)((ache_v_pt = ache_u_type_of_name(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); })))));
(void)((ache_v_tname = ((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))));
}
(void)(({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); int64_t _a1 = ache_v_pt; const char* _a2 = ache_v_tname; int64_t _a3 = 0LL; ache_u_sym_add(_a0, _a1, _a2, _a3); }));
}
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
}
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
(void)(ache_u_locals_truncate(0LL));
}
void ache_u_push_u8(__attribute__((unused)) int64_t ache_v_v) {
(void)(ache_arr_push(ache_v_bytes, (int64_t)(uintptr_t)((ache_v_v & 0xFFLL))));
}
void ache_u_push_u16(__attribute__((unused)) int64_t ache_v_v) {
(void)(ache_u_push_u8(ache_v_v));
(void)(ache_u_push_u8((ache_v_v >> 8LL)));
}
void ache_u_push_u32(__attribute__((unused)) int64_t ache_v_v) {
(void)(ache_u_push_u16(ache_v_v));
(void)(ache_u_push_u16((ache_v_v >> 16LL)));
}
void ache_u_push_u64(__attribute__((unused)) int64_t ache_v_v) {
(void)(ache_u_push_u32(ache_v_v));
(void)(ache_u_push_u32((ache_v_v >> 32LL)));
}
void ache_u_push_zeros(__attribute__((unused)) int64_t ache_v_n) {
int64_t ache_v_i = 0LL; (void)ache_v_i;
while ((ache_v_i < ache_v_n)) {
(void)(ache_u_push_u8(0LL));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
const char* ache_u_esc_path(__attribute__((unused)) const char* ache_v_s) {
int64_t ache_v_n = ache_str_len(ache_v_s); (void)ache_v_n;
int64_t ache_v_i = 0LL; (void)ache_v_i;
while ((ache_v_i < ache_v_n)) {
int64_t ache_v_c = ache_byte_at(ache_v_s, ache_v_i); (void)ache_v_c;
if (((ache_v_c < 32LL) || (ache_v_c == 127LL))) {
break;
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
if ((ache_v_i == ache_v_n)) {
return ache_v_s;
}
const char* ache_v_hex = "0123456789abcdef"; (void)ache_v_hex;
AcheArray* ache_v_parts = ache_split("", ","); (void)ache_v_parts;
int64_t ache_v_start = 0LL; (void)ache_v_start;
while ((ache_v_i < ache_v_n)) {
int64_t ache_v_c = ache_byte_at(ache_v_s, ache_v_i); (void)ache_v_c;
if (((ache_v_c < 32LL) || (ache_v_c == 127LL))) {
if ((ache_v_i > ache_v_start)) {
(void)(({ AcheArray* _a0 = ache_v_parts; const char* _a1 = ache_slice(ache_v_s, ache_v_start, ache_v_i); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
(void)(({ AcheArray* _a0 = ache_v_parts; const char* _a1 = ({ const char* _a1 = ({ const char* _a0 = ache_v_hex; int64_t _a1 = (ache_v_c / 16LL); int64_t _a2 = ((int64_t)((uint64_t)((ache_v_c / 16LL)) + (uint64_t)(1LL))); ache_slice(_a0, _a1, _a2); }); const char* _a2 = ({ const char* _a0 = ache_v_hex; int64_t _a1 = (ache_v_c % 16LL); int64_t _a2 = ((int64_t)((uint64_t)((ache_v_c % 16LL)) + (uint64_t)(1LL))); ache_slice(_a0, _a1, _a2); }); ache_concat(3, (const char*[]){"\\x", _a1, _a2}); }); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
(void)((ache_v_start = ache_v_i));
}
else {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
if ((ache_v_start < ache_v_n)) {
(void)(({ AcheArray* _a0 = ache_v_parts; const char* _a1 = ache_slice(ache_v_s, ache_v_start, ache_v_n); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
return ache_join(ache_v_parts, "");
}
void ache_u_emit_u8(__attribute__((unused)) int64_t ache_v_v) {
(void)(ache_arr_push(ache_v_code, (int64_t)(uintptr_t)((ache_v_v & 0xFFLL))));
}
void ache_u_emit_u32(__attribute__((unused)) int64_t ache_v_v) {
(void)(ache_u_emit_u8(ache_v_v));
(void)(ache_u_emit_u8((ache_v_v >> 8LL)));
(void)(ache_u_emit_u8((ache_v_v >> 16LL)));
(void)(ache_u_emit_u8((ache_v_v >> 24LL)));
}
void ache_u_emit_u64(__attribute__((unused)) int64_t ache_v_v) {
(void)(ache_u_emit_u32(ache_v_v));
(void)(ache_u_emit_u32((ache_v_v >> 32LL)));
}
void ache_u_emit_bytes(__attribute__((unused)) const char* ache_v_s) {
int64_t ache_v_i = 0LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_str_len(ache_v_s); (_a0 < _a1); })) {
(void)(ache_u_emit_u8(ache_byte_at(ache_v_s, ache_v_i)));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
void ache_u_emit_rex(__attribute__((unused)) bool ache_v_w, __attribute__((unused)) bool ache_v_r, __attribute__((unused)) bool ache_v_x, __attribute__((unused)) bool ache_v_b) {
int64_t ache_v_v = 0x40LL; (void)ache_v_v;
if (ache_v_w) {
(void)(({ int64_t _v = ache_v_v; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(8LL)); ache_v_v = _v; _v; }));
}
if (ache_v_r) {
(void)(({ int64_t _v = ache_v_v; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(4LL)); ache_v_v = _v; _v; }));
}
if (ache_v_x) {
(void)(({ int64_t _v = ache_v_v; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(2LL)); ache_v_v = _v; _v; }));
}
if (ache_v_b) {
(void)(({ int64_t _v = ache_v_v; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_v = _v; _v; }));
}
(void)(ache_u_emit_u8(ache_v_v));
}
void ache_u_emit_modrm(__attribute__((unused)) int64_t ache_v_mod, __attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_rm) {
(void)(ache_u_emit_u8(({ int64_t _a0 = ({ int64_t _a0 = ((int64_t)((uint64_t)(ache_v_mod) << 6LL)); int64_t _a1 = ((int64_t)((uint64_t)((ache_v_reg & 7LL)) << 3LL)); (_a0 | _a1); }); int64_t _a1 = (ache_v_rm & 7LL); (_a0 | _a1); })));
}
int64_t ache_u_label_new() {
(void)(ache_arr_push(ache_v_labels, (int64_t)(uintptr_t)(-1LL)));
return ((int64_t)((uint64_t)((ache_v_labels)->len) - (uint64_t)(1LL)));
}
void ache_u_label_define(__attribute__((unused)) int64_t ache_v_id) {
if ((((ache_v_id < 0LL) || ({ int64_t _a0 = ache_v_id; int64_t _a1 = (ache_v_labels)->len; (_a0 >= _a1); })) || (ache_arr_get(ache_v_labels, ache_v_id) >= 0LL))) {
(void)((ache_v_label_error = true));
return;
}
(void)(({ AcheArray* _a = ache_v_labels; int64_t _i = ache_v_id; int64_t _v = (int64_t)(uintptr_t)((ache_v_code)->len); ache_arr_set(_a, _i, _v); _v; }));
}
void ache_u_emit_rel32_add(__attribute__((unused)) int64_t ache_v_label, __attribute__((unused)) int64_t ache_v_addend) {
(void)(({ AcheArray* _a0 = ache_v_fix_pos; int64_t _a1 = (ache_v_code)->len; ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(ache_arr_push(ache_v_fix_label, (int64_t)(uintptr_t)(ache_v_label)));
(void)(ache_arr_push(ache_v_fix_addend, (int64_t)(uintptr_t)(ache_v_addend)));
(void)(ache_u_emit_u32(0LL));
}
void ache_u_emit_rel32(__attribute__((unused)) int64_t ache_v_label) {
(void)(ache_u_emit_rel32_add(ache_v_label, 0LL));
}
bool ache_u_patch_labels() {
if (ache_v_label_error) {
return false;
}
int64_t ache_v_i = 0LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = (ache_v_fix_pos)->len; (_a0 < _a1); })) {
int64_t ache_v_target = ({ AcheArray* _a0 = ache_v_labels; int64_t _a1 = ache_arr_get(ache_v_fix_label, ache_v_i); ache_arr_get(_a0, _a1); }); (void)ache_v_target;
if ((ache_v_target < 0LL)) {
return false;
}
int64_t ache_v_disp = ({ int64_t _a0 = ({ int64_t _a0 = ache_v_target; int64_t _a1 = ache_arr_get(ache_v_fix_addend, ache_v_i); ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); int64_t _a1 = ((int64_t)((uint64_t)(ache_arr_get(ache_v_fix_pos, ache_v_i)) + (uint64_t)(4LL))); ((int64_t)((uint64_t)(_a0) - (uint64_t)(_a1))); }); (void)ache_v_disp;
int64_t ache_v_j = 0LL; (void)ache_v_j;
while ((ache_v_j < 4LL)) {
(void)(({ AcheArray* _a = ache_v_code; int64_t _i = ({ int64_t _a0 = ache_arr_get(ache_v_fix_pos, ache_v_i); int64_t _a1 = ache_v_j; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); int64_t _v = (int64_t)(uintptr_t)((ache_shr(ache_v_disp, ((int64_t)((uint64_t)(ache_v_j) * (uint64_t)(8LL)))) & 0xFFLL)); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
return true;
}
void ache_u_emit_mov_imm32(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_imm) {
if ((ache_v_reg >= 8LL)) {
(void)(ache_u_emit_rex(false, false, false, true));
}
(void)(ache_u_emit_u8(((int64_t)((uint64_t)(0xB8LL) + (uint64_t)((ache_v_reg & 7LL))))));
(void)(ache_u_emit_u32(ache_v_imm));
}
void ache_u_emit_lea_rip_add(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_label, __attribute__((unused)) int64_t ache_v_addend) {
(void)(ache_u_emit_rex(true, (ache_v_reg >= 8LL), false, false));
(void)(ache_u_emit_u8(0x8DLL));
(void)(ache_u_emit_modrm(0LL, ache_v_reg, 5LL));
(void)(ache_u_emit_rel32_add(ache_v_label, ache_v_addend));
}
void ache_u_emit_lea_rip(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_label) {
(void)(ache_u_emit_lea_rip_add(ache_v_reg, ache_v_label, 0LL));
}
void ache_u_emit_mov_load_rip_add(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_label, __attribute__((unused)) int64_t ache_v_addend) {
(void)(ache_u_emit_rex(true, (ache_v_reg >= 8LL), false, false));
(void)(ache_u_emit_u8(0x8BLL));
(void)(ache_u_emit_modrm(0LL, ache_v_reg, 5LL));
(void)(ache_u_emit_rel32_add(ache_v_label, ache_v_addend));
}
void ache_u_emit_mov_load_rip(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_label) {
(void)(ache_u_emit_mov_load_rip_add(ache_v_reg, ache_v_label, 0LL));
}
void ache_u_emit_mov_store_rip_add(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_label, __attribute__((unused)) int64_t ache_v_addend) {
(void)(ache_u_emit_rex(true, (ache_v_reg >= 8LL), false, false));
(void)(ache_u_emit_u8(0x89LL));
(void)(ache_u_emit_modrm(0LL, ache_v_reg, 5LL));
(void)(ache_u_emit_rel32_add(ache_v_label, ache_v_addend));
}
void ache_u_emit_mov_store_rip(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_label) {
(void)(ache_u_emit_mov_store_rip_add(ache_v_reg, ache_v_label, 0LL));
}
void ache_u_emit_syscall() {
(void)(ache_u_emit_u8(0x0FLL));
(void)(ache_u_emit_u8(0x05LL));
}
void ache_u_emit_push(__attribute__((unused)) int64_t ache_v_reg) {
if ((ache_v_reg >= 8LL)) {
(void)(ache_u_emit_rex(false, false, false, true));
}
(void)(ache_u_emit_u8(((int64_t)((uint64_t)(0x50LL) + (uint64_t)((ache_v_reg & 7LL))))));
}
void ache_u_emit_pop(__attribute__((unused)) int64_t ache_v_reg) {
if ((ache_v_reg >= 8LL)) {
(void)(ache_u_emit_rex(false, false, false, true));
}
(void)(ache_u_emit_u8(((int64_t)((uint64_t)(0x58LL) + (uint64_t)((ache_v_reg & 7LL))))));
}
void ache_u_emit_mov_rr(__attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src) {
(void)(ache_u_emit_rex(true, (ache_v_src >= 8LL), false, (ache_v_dst >= 8LL)));
(void)(ache_u_emit_u8(0x89LL));
(void)(ache_u_emit_modrm(3LL, ache_v_src, ache_v_dst));
}
void ache_u_emit_mov_load_mem(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_ptr, __attribute__((unused)) int64_t ache_v_disp) {
(void)(ache_u_emit_rex(true, (ache_v_reg >= 8LL), false, (ache_v_ptr >= 8LL)));
(void)(ache_u_emit_u8(0x8BLL));
(void)(ache_u_emit_modrm(2LL, ache_v_reg, ache_v_ptr));
if (((ache_v_ptr & 7LL) == 4LL)) {
(void)(ache_u_emit_u8(0x24LL));
}
(void)(ache_u_emit_u32(ache_v_disp));
}
void ache_u_emit_mov_store_mem(__attribute__((unused)) int64_t ache_v_ptr, __attribute__((unused)) int64_t ache_v_disp, __attribute__((unused)) int64_t ache_v_reg) {
(void)(ache_u_emit_rex(true, (ache_v_reg >= 8LL), false, (ache_v_ptr >= 8LL)));
(void)(ache_u_emit_u8(0x89LL));
(void)(ache_u_emit_modrm(2LL, ache_v_reg, ache_v_ptr));
if (((ache_v_ptr & 7LL) == 4LL)) {
(void)(ache_u_emit_u8(0x24LL));
}
(void)(ache_u_emit_u32(ache_v_disp));
}
void ache_u_emit_mov_load_rbp(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_disp) {
(void)(ache_u_emit_mov_load_mem(ache_v_reg, ache_v_rbp, ache_v_disp));
}
void ache_u_emit_mov_store_rbp(__attribute__((unused)) int64_t ache_v_disp, __attribute__((unused)) int64_t ache_v_reg) {
(void)(ache_u_emit_mov_store_mem(ache_v_rbp, ache_v_disp, ache_v_reg));
}
void ache_u_emit_add_rr(__attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src) {
(void)(ache_u_emit_rex(true, (ache_v_src >= 8LL), false, (ache_v_dst >= 8LL)));
(void)(ache_u_emit_u8(0x01LL));
(void)(ache_u_emit_modrm(3LL, ache_v_src, ache_v_dst));
}
void ache_u_emit_sub_rr(__attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src) {
(void)(ache_u_emit_rex(true, (ache_v_src >= 8LL), false, (ache_v_dst >= 8LL)));
(void)(ache_u_emit_u8(0x29LL));
(void)(ache_u_emit_modrm(3LL, ache_v_src, ache_v_dst));
}
void ache_u_emit_cmp_rr(__attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src) {
(void)(ache_u_emit_rex(true, (ache_v_src >= 8LL), false, (ache_v_dst >= 8LL)));
(void)(ache_u_emit_u8(0x39LL));
(void)(ache_u_emit_modrm(3LL, ache_v_src, ache_v_dst));
}
void ache_u_emit_jmp(__attribute__((unused)) int64_t ache_v_label) {
(void)(ache_u_emit_u8(0xE9LL));
(void)(ache_u_emit_rel32(ache_v_label));
}
void ache_u_emit_jcc(__attribute__((unused)) int64_t ache_v_cc, __attribute__((unused)) int64_t ache_v_label) {
(void)(ache_u_emit_u8(0x0FLL));
(void)(ache_u_emit_u8(((int64_t)((uint64_t)(0x80LL) + (uint64_t)((ache_v_cc & 0xFLL))))));
(void)(ache_u_emit_rel32(ache_v_label));
}
void ache_u_emit_sub_rsp(__attribute__((unused)) int64_t ache_v_imm) {
(void)(ache_u_emit_rex(true, false, false, false));
(void)(ache_u_emit_u8(0x81LL));
(void)(ache_u_emit_modrm(3LL, 5LL, ache_v_rsp));
(void)(ache_u_emit_u32(ache_v_imm));
}
void ache_u_emit_call(__attribute__((unused)) int64_t ache_v_label) {
(void)(ache_u_emit_u8(0xE8LL));
(void)(ache_u_emit_rel32(ache_v_label));
}
void ache_u_emit_call_reg(__attribute__((unused)) int64_t ache_v_reg) {
if ((ache_v_reg >= 8LL)) {
(void)(ache_u_emit_rex(false, false, false, true));
}
(void)(ache_u_emit_u8(0xFFLL));
(void)(ache_u_emit_modrm(3LL, 2LL, ache_v_reg));
}
void ache_u_emit_jmp_reg(__attribute__((unused)) int64_t ache_v_reg) {
if ((ache_v_reg >= 8LL)) {
(void)(ache_u_emit_rex(false, false, false, true));
}
(void)(ache_u_emit_u8(0xFFLL));
(void)(ache_u_emit_modrm(3LL, 4LL, ache_v_reg));
}
void ache_u_emit_lea_mem(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_ptr, __attribute__((unused)) int64_t ache_v_disp) {
(void)(ache_u_emit_rex(true, (ache_v_reg >= 8LL), false, (ache_v_ptr >= 8LL)));
(void)(ache_u_emit_u8(0x8DLL));
(void)(ache_u_emit_modrm(2LL, ache_v_reg, ache_v_ptr));
if (((ache_v_ptr & 7LL) == 4LL)) {
(void)(ache_u_emit_u8(0x24LL));
}
(void)(ache_u_emit_u32(ache_v_disp));
}
void ache_u_emit_lea_rbp(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_disp) {
(void)(ache_u_emit_lea_mem(ache_v_reg, ache_v_rbp, ache_v_disp));
}
void ache_u_emit_xor_rr(__attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src) {
(void)(ache_u_emit_rex(true, (ache_v_src >= 8LL), false, (ache_v_dst >= 8LL)));
(void)(ache_u_emit_u8(0x31LL));
(void)(ache_u_emit_modrm(3LL, ache_v_src, ache_v_dst));
}
void ache_u_emit_test_rr(__attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src) {
(void)(ache_u_emit_rex(true, (ache_v_src >= 8LL), false, (ache_v_dst >= 8LL)));
(void)(ache_u_emit_u8(0x85LL));
(void)(ache_u_emit_modrm(3LL, ache_v_src, ache_v_dst));
}
void ache_u_emit_neg_rr(__attribute__((unused)) int64_t ache_v_reg) {
(void)(ache_u_emit_rex(true, false, false, (ache_v_reg >= 8LL)));
(void)(ache_u_emit_u8(0xF7LL));
(void)(ache_u_emit_modrm(3LL, 3LL, ache_v_reg));
}
void ache_u_emit_dec_rr(__attribute__((unused)) int64_t ache_v_reg) {
(void)(ache_u_emit_rex(true, false, false, (ache_v_reg >= 8LL)));
(void)(ache_u_emit_u8(0xFFLL));
(void)(ache_u_emit_modrm(3LL, 1LL, ache_v_reg));
}
void ache_u_emit_div_rr(__attribute__((unused)) int64_t ache_v_reg) {
(void)(ache_u_emit_rex(true, false, false, (ache_v_reg >= 8LL)));
(void)(ache_u_emit_u8(0xF7LL));
(void)(ache_u_emit_modrm(3LL, 6LL, ache_v_reg));
}
void ache_u_emit_add_imm8(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_imm) {
(void)(ache_u_emit_rex(true, false, false, (ache_v_reg >= 8LL)));
(void)(ache_u_emit_u8(0x83LL));
(void)(ache_u_emit_modrm(3LL, 0LL, ache_v_reg));
(void)(ache_u_emit_u8(ache_v_imm));
}
void ache_u_emit_mov_byte_mem_imm(__attribute__((unused)) int64_t ache_v_ptr, __attribute__((unused)) int64_t ache_v_imm) {
(void)(ache_u_emit_mov_byte_store_mem_imm(ache_v_ptr, 0LL, ache_v_imm));
}
void ache_u_emit_mov_byte_mem_reg(__attribute__((unused)) int64_t ache_v_ptr, __attribute__((unused)) int64_t ache_v_src) {
(void)(ache_u_emit_mov_byte_store_mem_reg(ache_v_ptr, 0LL, ache_v_src));
}
void ache_u_emit_mov_byte_store_mem_imm(__attribute__((unused)) int64_t ache_v_ptr, __attribute__((unused)) int64_t ache_v_disp, __attribute__((unused)) int64_t ache_v_imm) {
if ((ache_v_ptr >= 8LL)) {
(void)(ache_u_emit_rex(false, false, false, true));
}
(void)(ache_u_emit_u8(0xC6LL));
(void)(ache_u_emit_modrm(2LL, 0LL, ache_v_ptr));
if (((ache_v_ptr & 7LL) == 4LL)) {
(void)(ache_u_emit_u8(0x24LL));
}
(void)(ache_u_emit_u32(ache_v_disp));
(void)(ache_u_emit_u8(ache_v_imm));
}
void ache_u_emit_mov_byte_store_mem_reg(__attribute__((unused)) int64_t ache_v_ptr, __attribute__((unused)) int64_t ache_v_disp, __attribute__((unused)) int64_t ache_v_src) {
if (((ache_v_src >= 4LL) || (ache_v_ptr >= 8LL))) {
(void)(ache_u_emit_rex(false, (ache_v_src >= 8LL), false, (ache_v_ptr >= 8LL)));
}
(void)(ache_u_emit_u8(0x88LL));
(void)(ache_u_emit_modrm(2LL, ache_v_src, ache_v_ptr));
if (((ache_v_ptr & 7LL) == 4LL)) {
(void)(ache_u_emit_u8(0x24LL));
}
(void)(ache_u_emit_u32(ache_v_disp));
}
void ache_u_emit_mov_imm64(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_lo, __attribute__((unused)) int64_t ache_v_hi) {
(void)(ache_u_emit_rex(true, false, false, (ache_v_reg >= 8LL)));
(void)(ache_u_emit_u8(((int64_t)((uint64_t)(0xB8LL) + (uint64_t)((ache_v_reg & 7LL))))));
(void)(ache_u_emit_u32(ache_v_lo));
(void)(ache_u_emit_u32(ache_v_hi));
}
void ache_u_emit_mov_imm32_sext(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_imm) {
(void)(ache_u_emit_rex(true, false, false, (ache_v_reg >= 8LL)));
(void)(ache_u_emit_u8(0xC7LL));
(void)(ache_u_emit_modrm(3LL, 0LL, ache_v_reg));
(void)(ache_u_emit_u32(ache_v_imm));
}
void ache_u_emit_mov_imm(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_imm) {
if (((ache_v_imm >= -2147483648LL) && (ache_v_imm <= 2147483647LL))) {
(void)(ache_u_emit_mov_imm32_sext(ache_v_reg, ache_v_imm));
}
else {
(void)(({ int64_t _a0 = ache_v_reg; int64_t _a1 = (ache_v_imm & 0xFFFFFFFFLL); int64_t _a2 = (ache_v_imm >> 32LL); ache_u_emit_mov_imm64(_a0, _a1, _a2); }));
}
}
void ache_u_emit_imul_rr(__attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src) {
(void)(ache_u_emit_rex(true, (ache_v_dst >= 8LL), false, (ache_v_src >= 8LL)));
(void)(ache_u_emit_u8(0x0FLL));
(void)(ache_u_emit_u8(0xAFLL));
(void)(ache_u_emit_modrm(3LL, ache_v_dst, ache_v_src));
}
void ache_u_emit_imul_imm8(__attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src, __attribute__((unused)) int64_t ache_v_imm) {
(void)(ache_u_emit_rex(true, (ache_v_dst >= 8LL), false, (ache_v_src >= 8LL)));
(void)(ache_u_emit_u8(0x6BLL));
(void)(ache_u_emit_modrm(3LL, ache_v_dst, ache_v_src));
(void)(ache_u_emit_u8(ache_v_imm));
}
void ache_u_emit_imul_imm32(__attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src, __attribute__((unused)) int64_t ache_v_imm) {
(void)(ache_u_emit_rex(true, (ache_v_dst >= 8LL), false, (ache_v_src >= 8LL)));
(void)(ache_u_emit_u8(0x69LL));
(void)(ache_u_emit_modrm(3LL, ache_v_dst, ache_v_src));
(void)(ache_u_emit_u32(ache_v_imm));
}
void ache_u_emit_cqo() {
(void)(ache_u_emit_rex(true, false, false, false));
(void)(ache_u_emit_u8(0x99LL));
}
void ache_u_emit_idiv_rr(__attribute__((unused)) int64_t ache_v_reg) {
(void)(ache_u_emit_rex(true, false, false, (ache_v_reg >= 8LL)));
(void)(ache_u_emit_u8(0xF7LL));
(void)(ache_u_emit_modrm(3LL, 7LL, ache_v_reg));
}
void ache_u_emit_and_rr(__attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src) {
(void)(ache_u_emit_rex(true, (ache_v_src >= 8LL), false, (ache_v_dst >= 8LL)));
(void)(ache_u_emit_u8(0x21LL));
(void)(ache_u_emit_modrm(3LL, ache_v_src, ache_v_dst));
}
void ache_u_emit_or_rr(__attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src) {
(void)(ache_u_emit_rex(true, (ache_v_src >= 8LL), false, (ache_v_dst >= 8LL)));
(void)(ache_u_emit_u8(0x09LL));
(void)(ache_u_emit_modrm(3LL, ache_v_src, ache_v_dst));
}
void ache_u_emit_shift_cl(__attribute__((unused)) int64_t ache_v_kind, __attribute__((unused)) int64_t ache_v_reg) {
(void)(ache_u_emit_rex(true, false, false, (ache_v_reg >= 8LL)));
(void)(ache_u_emit_u8(0xD3LL));
(void)(ache_u_emit_modrm(3LL, ache_v_kind, ache_v_reg));
}
void ache_u_emit_shift_imm8(__attribute__((unused)) int64_t ache_v_kind, __attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_imm) {
(void)(ache_u_emit_rex(true, false, false, (ache_v_reg >= 8LL)));
(void)(ache_u_emit_u8(0xC1LL));
(void)(ache_u_emit_modrm(3LL, ache_v_kind, ache_v_reg));
(void)(ache_u_emit_u8(ache_v_imm));
}
void ache_u_emit_cmp_imm8(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_imm) {
(void)(ache_u_emit_rex(true, false, false, (ache_v_reg >= 8LL)));
(void)(ache_u_emit_u8(0x83LL));
(void)(ache_u_emit_modrm(3LL, 7LL, ache_v_reg));
(void)(ache_u_emit_u8(ache_v_imm));
}
void ache_u_emit_setcc(__attribute__((unused)) int64_t ache_v_cc, __attribute__((unused)) int64_t ache_v_reg) {
if ((ache_v_reg >= 4LL)) {
(void)(ache_u_emit_rex(false, false, false, (ache_v_reg >= 8LL)));
}
(void)(ache_u_emit_u8(0x0FLL));
(void)(ache_u_emit_u8(((int64_t)((uint64_t)(0x90LL) + (uint64_t)((ache_v_cc & 0xFLL))))));
(void)(ache_u_emit_modrm(3LL, 0LL, ache_v_reg));
}
void ache_u_emit_alu_imm32(__attribute__((unused)) int64_t ache_v_kind, __attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_imm) {
(void)(ache_u_emit_rex(true, false, false, (ache_v_reg >= 8LL)));
(void)(ache_u_emit_u8(0x81LL));
(void)(ache_u_emit_modrm(3LL, ache_v_kind, ache_v_reg));
(void)(ache_u_emit_u32(ache_v_imm));
}
void ache_u_emit_movzx_byte_rip(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_label) {
(void)(ache_u_emit_rex(true, (ache_v_reg >= 8LL), false, false));
(void)(ache_u_emit_u8(0x0FLL));
(void)(ache_u_emit_u8(0xB6LL));
(void)(ache_u_emit_modrm(0LL, ache_v_reg, 5LL));
(void)(ache_u_emit_rel32(ache_v_label));
}
void ache_u_emit_movzx_byte_mem(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_ptr, __attribute__((unused)) int64_t ache_v_disp) {
(void)(ache_u_emit_rex(true, (ache_v_reg >= 8LL), false, (ache_v_ptr >= 8LL)));
(void)(ache_u_emit_u8(0x0FLL));
(void)(ache_u_emit_u8(0xB6LL));
(void)(ache_u_emit_modrm(2LL, ache_v_reg, ache_v_ptr));
if (((ache_v_ptr & 7LL) == 4LL)) {
(void)(ache_u_emit_u8(0x24LL));
}
(void)(ache_u_emit_u32(ache_v_disp));
}
void ache_u_emit_sib(__attribute__((unused)) int64_t ache_v_scale, __attribute__((unused)) int64_t ache_v_index, __attribute__((unused)) int64_t ache_v_base) {
(void)(ache_u_emit_u8(({ int64_t _a0 = ({ int64_t _a0 = ((int64_t)((uint64_t)((ache_v_scale & 3LL)) << 6LL)); int64_t _a1 = ((int64_t)((uint64_t)((ache_v_index & 7LL)) << 3LL)); (_a0 | _a1); }); int64_t _a1 = (ache_v_base & 7LL); (_a0 | _a1); })));
}
void ache_u_emit_mov_load_indexed(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_base, __attribute__((unused)) int64_t ache_v_index, __attribute__((unused)) int64_t ache_v_scale, __attribute__((unused)) int64_t ache_v_disp) {
(void)(ache_u_emit_rex(true, (ache_v_reg >= 8LL), (ache_v_index >= 8LL), (ache_v_base >= 8LL)));
(void)(ache_u_emit_u8(0x8BLL));
(void)(ache_u_emit_modrm(2LL, ache_v_reg, 4LL));
(void)(ache_u_emit_sib(ache_v_scale, ache_v_index, ache_v_base));
(void)(ache_u_emit_u32(ache_v_disp));
}
void ache_u_emit_mov_store_indexed(__attribute__((unused)) int64_t ache_v_base, __attribute__((unused)) int64_t ache_v_index, __attribute__((unused)) int64_t ache_v_scale, __attribute__((unused)) int64_t ache_v_disp, __attribute__((unused)) int64_t ache_v_reg) {
(void)(ache_u_emit_rex(true, (ache_v_reg >= 8LL), (ache_v_index >= 8LL), (ache_v_base >= 8LL)));
(void)(ache_u_emit_u8(0x89LL));
(void)(ache_u_emit_modrm(2LL, ache_v_reg, 4LL));
(void)(ache_u_emit_sib(ache_v_scale, ache_v_index, ache_v_base));
(void)(ache_u_emit_u32(ache_v_disp));
}
void ache_u_emit_movzx_byte_indexed(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_base, __attribute__((unused)) int64_t ache_v_index, __attribute__((unused)) int64_t ache_v_scale, __attribute__((unused)) int64_t ache_v_disp) {
(void)(ache_u_emit_rex(true, (ache_v_reg >= 8LL), (ache_v_index >= 8LL), (ache_v_base >= 8LL)));
(void)(ache_u_emit_u8(0x0FLL));
(void)(ache_u_emit_u8(0xB6LL));
(void)(ache_u_emit_modrm(2LL, ache_v_reg, 4LL));
(void)(ache_u_emit_sib(ache_v_scale, ache_v_index, ache_v_base));
(void)(ache_u_emit_u32(ache_v_disp));
}
void ache_u_emit_lea_indexed(__attribute__((unused)) int64_t ache_v_reg, __attribute__((unused)) int64_t ache_v_base, __attribute__((unused)) int64_t ache_v_index, __attribute__((unused)) int64_t ache_v_scale, __attribute__((unused)) int64_t ache_v_disp) {
(void)(ache_u_emit_rex(true, (ache_v_reg >= 8LL), (ache_v_index >= 8LL), (ache_v_base >= 8LL)));
(void)(ache_u_emit_u8(0x8DLL));
(void)(ache_u_emit_modrm(2LL, ache_v_reg, 4LL));
(void)(ache_u_emit_sib(ache_v_scale, ache_v_index, ache_v_base));
(void)(ache_u_emit_u32(ache_v_disp));
}
void ache_u_emit_not_rr(__attribute__((unused)) int64_t ache_v_reg) {
(void)(ache_u_emit_rex(true, false, false, (ache_v_reg >= 8LL)));
(void)(ache_u_emit_u8(0xF7LL));
(void)(ache_u_emit_modrm(3LL, 2LL, ache_v_reg));
}
void ache_u_emit_inc_rr(__attribute__((unused)) int64_t ache_v_reg) {
(void)(ache_u_emit_rex(true, false, false, (ache_v_reg >= 8LL)));
(void)(ache_u_emit_u8(0xFFLL));
(void)(ache_u_emit_modrm(3LL, 0LL, ache_v_reg));
}
void ache_u_emit_leave() {
(void)(ache_u_emit_u8(0xC9LL));
}
void ache_u_emit_ret() {
(void)(ache_u_emit_u8(0xC3LL));
}
int64_t ache_u_arg_reg(__attribute__((unused)) int64_t ache_v_i) {
if ((ache_v_i == 0LL)) {
return ache_v_rdi;
}
if ((ache_v_i == 1LL)) {
return ache_v_rsi;
}
if ((ache_v_i == 2LL)) {
return ache_v_rdx;
}
if ((ache_v_i == 3LL)) {
return ache_v_rcx;
}
if ((ache_v_i == 4LL)) {
return ache_v_r8;
}
if ((ache_v_i == 5LL)) {
return ache_v_r9;
}
return -1LL;
}
int64_t ache_u_frame_bytes(__attribute__((unused)) int64_t ache_v_n_slots) {
return ((int64_t)((uint64_t)((((int64_t)((uint64_t)(((int64_t)((uint64_t)(ache_v_n_slots) * (uint64_t)(8LL)))) + (uint64_t)(15LL))) / 16LL)) * (uint64_t)(16LL)));
}
int64_t ache_u_slot_disp(__attribute__((unused)) int64_t ache_v_i) {
return ((int64_t)((uint64_t)(((int64_t)(0 - (uint64_t)(((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL))))))) * (uint64_t)(8LL)));
}
int64_t ache_u_stack_arg_disp(__attribute__((unused)) int64_t ache_v_i) {
return ((int64_t)((uint64_t)(16LL) + (uint64_t)(((int64_t)((uint64_t)(((int64_t)((uint64_t)(ache_v_i) - (uint64_t)(6LL)))) * (uint64_t)(8LL))))));
}
void ache_u_emit_prologue(__attribute__((unused)) int64_t ache_v_n_slots) {
(void)(ache_u_emit_push(ache_v_rbp));
(void)(ache_u_emit_mov_rr(ache_v_rbp, ache_v_rsp));
int64_t ache_v_b = ache_u_frame_bytes(ache_v_n_slots); (void)ache_v_b;
if ((ache_v_b > 0LL)) {
(void)(ache_u_emit_sub_rsp(ache_v_b));
}
}
void ache_u_emit_epilogue() {
(void)(ache_u_emit_leave());
(void)(ache_u_emit_ret());
}
void ache_u_emit_spill_args(__attribute__((unused)) int64_t ache_v_n) {
int64_t ache_v_i = 0LL; (void)ache_v_i;
while (((ache_v_i < ache_v_n) && (ache_v_i < 6LL))) {
(void)(({ int64_t _a0 = ache_u_slot_disp(ache_v_i); int64_t _a1 = ache_u_arg_reg(ache_v_i); ache_u_emit_mov_store_rbp(_a0, _a1); }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
void ache_u_emit_add_rsp(__attribute__((unused)) int64_t ache_v_imm) {
(void)(ache_u_emit_alu_imm32(0LL, ache_v_rsp, ache_v_imm));
}
void ache_u_emit_trap_stub(__attribute__((unused)) int64_t ache_v_msg, __attribute__((unused)) int64_t ache_v_n, __attribute__((unused)) int64_t ache_v_write_fn) {
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(ache_u_emit_lea_rip(ache_v_rsi, ache_v_msg));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, ache_v_n));
(void)(ache_u_emit_call(ache_v_write_fn));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 1LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 60LL));
(void)(ache_u_emit_syscall());
}
void ache_u_emit_div_checked(__attribute__((unused)) int64_t ache_v_trap_zero, __attribute__((unused)) int64_t ache_v_trap_ovf) {
int64_t ache_v_ok = ache_u_label_new(); (void)ache_v_ok;
(void)(ache_u_emit_test_rr(ache_v_rsi, ache_v_rsi));
(void)(ache_u_emit_jcc(4LL, ache_v_trap_zero));
(void)(ache_u_emit_cmp_imm8(ache_v_rsi, -1LL));
(void)(ache_u_emit_jcc(5LL, ache_v_ok));
(void)(ache_u_emit_mov_imm64(ache_v_rcx, 0LL, 0x80000000LL));
(void)(ache_u_emit_cmp_rr(ache_v_rdi, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_trap_ovf));
(void)(ache_u_label_define(ache_v_ok));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
(void)(ache_u_emit_cqo());
(void)(ache_u_emit_idiv_rr(ache_v_rsi));
(void)(ache_u_emit_ret());
}
void ache_u_emit_mod_checked(__attribute__((unused)) int64_t ache_v_trap_zero) {
int64_t ache_v_zero = ache_u_label_new(); (void)ache_v_zero;
int64_t ache_v_ok = ache_u_label_new(); (void)ache_v_ok;
(void)(ache_u_emit_test_rr(ache_v_rsi, ache_v_rsi));
(void)(ache_u_emit_jcc(4LL, ache_v_trap_zero));
(void)(ache_u_emit_cmp_imm8(ache_v_rsi, -1LL));
(void)(ache_u_emit_jcc(5LL, ache_v_ok));
(void)(ache_u_emit_mov_imm64(ache_v_rcx, 0LL, 0x80000000LL));
(void)(ache_u_emit_cmp_rr(ache_v_rdi, ache_v_rcx));
(void)(ache_u_emit_jcc(5LL, ache_v_ok));
(void)(ache_u_label_define(ache_v_zero));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_ret());
(void)(ache_u_label_define(ache_v_ok));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
(void)(ache_u_emit_cqo());
(void)(ache_u_emit_idiv_rr(ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_shift_checked(__attribute__((unused)) int64_t ache_v_kind, __attribute__((unused)) int64_t ache_v_trap_range) {
(void)(ache_u_emit_cmp_imm8(ache_v_rsi, 63LL));
(void)(ache_u_emit_jcc(7LL, ache_v_trap_range));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
(void)(ache_u_emit_shift_cl(ache_v_kind, ache_v_rax));
(void)(ache_u_emit_ret());
}
void ache_u_emit_write_all() {
int64_t ache_v_loop_top = ache_u_label_new(); (void)ache_v_loop_top;
int64_t ache_v_fail = ache_u_label_new(); (void)ache_v_fail;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
int64_t ache_v_ok = ache_u_label_new(); (void)ache_v_ok;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rdx));
(void)(ache_u_label_define(ache_v_loop_top));
(void)(ache_u_emit_test_rr(ache_v_r13, ache_v_r13));
(void)(ache_u_emit_jcc(14LL, ache_v_ok));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r12));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r13));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_cmp_imm8(ache_v_rax, -4LL));
(void)(ache_u_emit_jcc(4LL, ache_v_loop_top));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(14LL, ache_v_fail));
(void)(ache_u_emit_add_rr(ache_v_r12, ache_v_rax));
(void)(ache_u_emit_sub_rr(ache_v_r13, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_loop_top));
(void)(ache_u_label_define(ache_v_fail));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_done));
(void)(ache_u_emit_mov_imm(ache_v_rax, -5LL));
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_ok));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_arena_alloc(__attribute__((unused)) int64_t ache_v_state, __attribute__((unused)) int64_t ache_v_off, __attribute__((unused)) int64_t ache_v_trap_oom) {
int64_t ache_v_slow = ache_u_label_new(); (void)ache_v_slow;
int64_t ache_v_chunk_ok = ache_u_label_new(); (void)ache_v_chunk_ok;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
int64_t ache_v_nonzero = ache_u_label_new(); (void)ache_v_nonzero;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_test_rr(ache_v_rdi, ache_v_rdi));
(void)(ache_u_emit_jcc(8LL, ache_v_trap_oom));
(void)(ache_u_emit_jcc(5LL, ache_v_nonzero));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 16LL));
(void)(ache_u_label_define(ache_v_nonzero));
(void)(ache_u_emit_add_imm8(ache_v_rdi, 15LL));
(void)(ache_u_emit_alu_imm32(4LL, ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_load_rip_add(ache_v_rax, ache_v_state, ache_v_off));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rbx));
(void)(ache_u_emit_cmp_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_jcc(2LL, ache_v_trap_oom));
(void)(ache_u_emit_mov_load_rip_add(ache_v_rdx, ache_v_state, ((int64_t)((uint64_t)(ache_v_off) + (uint64_t)(8LL)))));
(void)(ache_u_emit_cmp_rr(ache_v_rcx, ache_v_rdx));
(void)(ache_u_emit_jcc(7LL, ache_v_slow));
(void)(ache_u_emit_mov_store_rip_add(ache_v_rcx, ache_v_state, ache_v_off));
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_slow));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rbx));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_r12, 1048576LL));
(void)(ache_u_emit_jcc(3LL, ache_v_chunk_ok));
(void)(ache_u_emit_mov_imm32(ache_v_r12, 1048576LL));
(void)(ache_u_label_define(ache_v_chunk_ok));
(void)(ache_u_emit_alu_imm32(0LL, ache_v_r12, 4095LL));
(void)(ache_u_emit_alu_imm32(4LL, ache_v_r12, -4096LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 9LL));
(void)(ache_u_emit_xor_rr(ache_v_rdi, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r12));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 3LL));
(void)(ache_u_emit_mov_imm32(ache_v_r10, 0x22LL));
(void)(ache_u_emit_mov_imm(ache_v_r8, -1LL));
(void)(ache_u_emit_xor_rr(ache_v_r9, ache_v_r9));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, -4095LL));
(void)(ache_u_emit_jcc(3LL, ache_v_trap_oom));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rbx));
(void)(ache_u_emit_mov_store_rip_add(ache_v_rcx, ache_v_state, ache_v_off));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_r12));
(void)(ache_u_emit_mov_store_rip_add(ache_v_rcx, ache_v_state, ((int64_t)((uint64_t)(ache_v_off) + (uint64_t)(8LL)))));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_memcpy() {
int64_t ache_v_loop_top = ache_u_label_new(); (void)ache_v_loop_top;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_mov_rr(ache_v_r8, ache_v_rdi));
(void)(ache_u_label_define(ache_v_loop_top));
(void)(ache_u_emit_test_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_jcc(14LL, ache_v_done));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rsi, 0LL));
(void)(ache_u_emit_mov_byte_mem_reg(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_inc_rr(ache_v_rdi));
(void)(ache_u_emit_inc_rr(ache_v_rsi));
(void)(ache_u_emit_dec_rr(ache_v_rdx));
(void)(ache_u_emit_jmp(ache_v_loop_top));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r8));
(void)(ache_u_emit_ret());
}
void ache_u_emit_memset() {
int64_t ache_v_loop_top = ache_u_label_new(); (void)ache_v_loop_top;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_mov_rr(ache_v_r8, ache_v_rdi));
(void)(ache_u_label_define(ache_v_loop_top));
(void)(ache_u_emit_test_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_jcc(14LL, ache_v_done));
(void)(ache_u_emit_mov_byte_mem_reg(ache_v_rdi, ache_v_rsi));
(void)(ache_u_emit_inc_rr(ache_v_rdi));
(void)(ache_u_emit_dec_rr(ache_v_rdx));
(void)(ache_u_emit_jmp(ache_v_loop_top));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r8));
(void)(ache_u_emit_ret());
}
void ache_u_emit_memcmp() {
int64_t ache_v_loop_top = ache_u_label_new(); (void)ache_v_loop_top;
int64_t ache_v_diff = ache_u_label_new(); (void)ache_v_diff;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_label_define(ache_v_loop_top));
(void)(ache_u_emit_test_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_jcc(14LL, ache_v_done));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rdi, 0LL));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rcx, ache_v_rsi, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(5LL, ache_v_diff));
(void)(ache_u_emit_inc_rr(ache_v_rdi));
(void)(ache_u_emit_inc_rr(ache_v_rsi));
(void)(ache_u_emit_dec_rr(ache_v_rdx));
(void)(ache_u_emit_jmp(ache_v_loop_top));
(void)(ache_u_label_define(ache_v_diff));
(void)(ache_u_emit_sub_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_ret());
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_ret());
}
void ache_u_emit_strlen() {
int64_t ache_v_loop_top = ache_u_label_new(); (void)ache_v_loop_top;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_label_define(ache_v_loop_top));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rcx, ache_v_rdi, ache_v_rax, 0LL, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_done));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_loop_top));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_ret());
}
void ache_u_emit_strcat(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_alloc_fn, __attribute__((unused)) int64_t ache_v_memcpy_fn, __attribute__((unused)) int64_t ache_v_trap_oom) {
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_push(ache_v_r14));
(void)(ache_u_emit_push(ache_v_r15));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r12));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r14, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r13));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_r14));
(void)(ache_u_emit_jcc(2LL, ache_v_trap_oom));
(void)(ache_u_emit_add_imm8(ache_v_rdi, 1LL));
(void)(ache_u_emit_jcc(2LL, ache_v_trap_oom));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_rr(ache_v_r15, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r15));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r13));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r15));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r12));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r14));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_r15));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_r13));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_r14));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r15));
(void)(ache_u_emit_pop(ache_v_r15));
(void)(ache_u_emit_pop(ache_v_r14));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_strcmp() {
int64_t ache_v_loop_top = ache_u_label_new(); (void)ache_v_loop_top;
int64_t ache_v_diff = ache_u_label_new(); (void)ache_v_diff;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_label_define(ache_v_loop_top));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rdi, 0LL));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rcx, ache_v_rsi, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(5LL, ache_v_diff));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_done));
(void)(ache_u_emit_inc_rr(ache_v_rdi));
(void)(ache_u_emit_inc_rr(ache_v_rsi));
(void)(ache_u_emit_jmp(ache_v_loop_top));
(void)(ache_u_label_define(ache_v_diff));
(void)(ache_u_emit_sub_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_ret());
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_ret());
}
void ache_u_emit_print_str(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_write_fn) {
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 1LL));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_call(ache_v_write_fn));
(void)(ache_u_emit_sub_rsp(16LL));
(void)(ache_u_emit_mov_byte_store_mem_imm(ache_v_rsp, 0LL, 10LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 1LL));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rsp));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 1LL));
(void)(ache_u_emit_call(ache_v_write_fn));
(void)(ache_u_emit_add_rsp(16LL));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_byte_at(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_trap_oob) {
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_sub_rsp(16LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 0LL, ache_v_rsi));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_jcc(3LL, ache_v_trap_oob));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_add_rsp(16LL));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_slice(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_alloc_fn, __attribute__((unused)) int64_t ache_v_memcpy_fn, __attribute__((unused)) int64_t ache_v_trap_oob) {
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_push(ache_v_r14));
(void)(ache_u_emit_push(ache_v_r15));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rdx));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r14, ache_v_rax));
(void)(ache_u_emit_cmp_rr(ache_v_r12, ache_v_r14));
(void)(ache_u_emit_jcc(7LL, ache_v_trap_oob));
(void)(ache_u_emit_cmp_rr(ache_v_r13, ache_v_r12));
(void)(ache_u_emit_jcc(12LL, ache_v_trap_oob));
(void)(ache_u_emit_cmp_rr(ache_v_r13, ache_v_r14));
(void)(ache_u_emit_jcc(15LL, ache_v_trap_oob));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r13));
(void)(ache_u_emit_sub_rr(ache_v_rdi, ache_v_r12));
(void)(ache_u_emit_add_imm8(ache_v_rdi, 1LL));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_rr(ache_v_r15, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r15));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_add_rr(ache_v_rsi, ache_v_r12));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r13));
(void)(ache_u_emit_sub_rr(ache_v_rdx, ache_v_r12));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_r15));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_r13));
(void)(ache_u_emit_sub_rr(ache_v_rcx, ache_v_r12));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r15));
(void)(ache_u_emit_pop(ache_v_r15));
(void)(ache_u_emit_pop(ache_v_r14));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_chr(__attribute__((unused)) int64_t ache_v_alloc_fn, __attribute__((unused)) int64_t ache_v_trap_range) {
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rdi));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rcx, 254LL));
(void)(ache_u_emit_jcc(7LL, ache_v_trap_range));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_byte_mem_reg(ache_v_rax, ache_v_rbx));
(void)(ache_u_emit_mov_byte_store_mem_imm(ache_v_rax, 1LL, 0LL));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_str(__attribute__((unused)) int64_t ache_v_alloc_fn, __attribute__((unused)) int64_t ache_v_memcpy_fn) {
int64_t ache_v_positive = ache_u_label_new(); (void)ache_v_positive;
int64_t ache_v_digits = ache_u_label_new(); (void)ache_v_digits;
int64_t ache_v_copy_label = ache_u_label_new(); (void)ache_v_copy_label;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_sub_rsp(32LL));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
(void)(ache_u_emit_xor_rr(ache_v_r12, ache_v_r12));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(13LL, ache_v_positive));
(void)(ache_u_emit_neg_rr(ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_r12, 1LL));
(void)(ache_u_label_define(ache_v_positive));
(void)(ache_u_emit_lea_mem(ache_v_rsi, ache_v_rsp, 32LL));
(void)(ache_u_emit_dec_rr(ache_v_rsi));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rsi, 0LL));
(void)(ache_u_label_define(ache_v_digits));
(void)(ache_u_emit_xor_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 10LL));
(void)(ache_u_emit_div_rr(ache_v_rcx));
(void)(ache_u_emit_add_imm8(ache_v_rdx, 48LL));
(void)(ache_u_emit_dec_rr(ache_v_rsi));
(void)(ache_u_emit_mov_byte_mem_reg(ache_v_rsi, ache_v_rdx));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_digits));
(void)(ache_u_emit_test_rr(ache_v_r12, ache_v_r12));
(void)(ache_u_emit_jcc(4LL, ache_v_copy_label));
(void)(ache_u_emit_dec_rr(ache_v_rsi));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rsi, 45LL));
(void)(ache_u_label_define(ache_v_copy_label));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rsi));
(void)(ache_u_emit_lea_mem(ache_v_r13, ache_v_rsp, 32LL));
(void)(ache_u_emit_sub_rr(ache_v_r13, ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r13));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r13));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r12));
(void)(ache_u_emit_add_rsp(32LL));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_parse_int(__attribute__((unused)) int64_t ache_v_trap_invalid, __attribute__((unused)) int64_t ache_v_trap_range, __attribute__((unused)) bool ache_v_or_mode) {
int64_t ache_v_skip_lead = ache_u_label_new(); (void)ache_v_skip_lead;
int64_t ache_v_lead_adv = ache_u_label_new(); (void)ache_v_lead_adv;
int64_t ache_v_sign = ache_u_label_new(); (void)ache_v_sign;
int64_t ache_v_plus = ache_u_label_new(); (void)ache_v_plus;
int64_t ache_v_have_lim = ache_u_label_new(); (void)ache_v_have_lim;
int64_t ache_v_digits = ache_u_label_new(); (void)ache_v_digits;
int64_t ache_v_skip_trail = ache_u_label_new(); (void)ache_v_skip_trail;
int64_t ache_v_trail_adv = ache_u_label_new(); (void)ache_v_trail_adv;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
int64_t ache_v_ret = ache_u_label_new(); (void)ache_v_ret;
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rdi));
(void)(ache_u_emit_xor_rr(ache_v_r10, ache_v_r10));
(void)(ache_u_emit_xor_rr(ache_v_r11, ache_v_r11));
(void)(ache_u_label_define(ache_v_skip_lead));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rcx, ache_v_rsi, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 32LL));
(void)(ache_u_emit_jcc(4LL, ache_v_lead_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 9LL));
(void)(ache_u_emit_jcc(4LL, ache_v_lead_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 10LL));
(void)(ache_u_emit_jcc(4LL, ache_v_lead_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 13LL));
(void)(ache_u_emit_jcc(5LL, ache_v_sign));
(void)(ache_u_label_define(ache_v_lead_adv));
(void)(ache_u_emit_inc_rr(ache_v_rsi));
(void)(ache_u_emit_jmp(ache_v_skip_lead));
(void)(ache_u_label_define(ache_v_sign));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 43LL));
(void)(ache_u_emit_jcc(4LL, ache_v_plus));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 45LL));
(void)(ache_u_emit_jcc(5LL, ache_v_have_lim));
(void)(ache_u_emit_mov_imm32(ache_v_r11, 1LL));
(void)(ache_u_label_define(ache_v_plus));
(void)(ache_u_emit_inc_rr(ache_v_rsi));
(void)(ache_u_label_define(ache_v_have_lim));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rcx, ache_v_rsi, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_add_imm8(ache_v_rax, -48LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 9LL));
(void)(ache_u_emit_jcc(7LL, ache_v_trap_invalid));
(void)(ache_u_emit_mov_imm64(ache_v_r8, 0xFFFFFFFFLL, 0x7FFFFFFFLL));
(void)(ache_u_emit_test_rr(ache_v_r11, ache_v_r11));
(void)(ache_u_emit_jcc(4LL, ache_v_digits));
(void)(ache_u_emit_mov_imm64(ache_v_r8, 0LL, 0x80000000LL));
(void)(ache_u_label_define(ache_v_digits));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rcx, ache_v_rsi, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_add_imm8(ache_v_rax, -48LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 9LL));
(void)(ache_u_emit_jcc(7LL, ache_v_skip_trail));
(void)(ache_u_emit_mov_rr(ache_v_r9, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r8));
(void)(ache_u_emit_sub_rr(ache_v_rax, ache_v_r9));
(void)(ache_u_emit_xor_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 10LL));
(void)(ache_u_emit_div_rr(ache_v_rcx));
(void)(ache_u_emit_cmp_rr(ache_v_r10, ache_v_rax));
(void)(ache_u_emit_jcc(7LL, ache_v_trap_range));
(void)(ache_u_emit_imul_imm8(ache_v_r10, ache_v_r10, 10LL));
(void)(ache_u_emit_add_rr(ache_v_r10, ache_v_r9));
(void)(ache_u_emit_inc_rr(ache_v_rsi));
(void)(ache_u_emit_jmp(ache_v_digits));
(void)(ache_u_label_define(ache_v_skip_trail));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rcx, ache_v_rsi, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 32LL));
(void)(ache_u_emit_jcc(4LL, ache_v_trail_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 9LL));
(void)(ache_u_emit_jcc(4LL, ache_v_trail_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 10LL));
(void)(ache_u_emit_jcc(4LL, ache_v_trail_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 13LL));
(void)(ache_u_emit_jcc(5LL, ache_v_done));
(void)(ache_u_label_define(ache_v_trail_adv));
(void)(ache_u_emit_inc_rr(ache_v_rsi));
(void)(ache_u_emit_jmp(ache_v_skip_trail));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_test_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_jcc(5LL, ache_v_trap_invalid));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r10));
(void)(ache_u_emit_test_rr(ache_v_r11, ache_v_r11));
(void)(ache_u_emit_jcc(4LL, ache_v_ret));
(void)(ache_u_emit_neg_rr(ache_v_rax));
(void)(ache_u_label_define(ache_v_ret));
if (ache_v_or_mode) {
(void)(ache_u_emit_pop(ache_v_rbx));
}
(void)(ache_u_emit_ret());
}
void ache_u_emit_starts_with(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_memcmp_fn) {
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r12));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r12));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r13));
(void)(ache_u_emit_call(ache_v_memcmp_fn));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_ends_with(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_memcmp_fn) {
int64_t ache_v_too_long = ache_u_label_new(); (void)ache_v_too_long;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r12));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_r13));
(void)(ache_u_emit_jcc(12LL, ache_v_too_long));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_sub_rr(ache_v_rdi, ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r12));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r13));
(void)(ache_u_emit_call(ache_v_memcmp_fn));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_too_long));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_is_digit() {
(void)(ache_u_emit_add_imm8(ache_v_rdi, -48LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rdi, 9LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(6LL, ache_v_rax));
(void)(ache_u_emit_ret());
}
void ache_u_emit_is_hex_digit() {
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rdi));
(void)(ache_u_emit_add_imm8(ache_v_rcx, -48LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 9LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(6LL, ache_v_rax));
(void)(ache_u_emit_alu_imm32(1LL, ache_v_rdi, 32LL));
(void)(ache_u_emit_add_imm8(ache_v_rdi, -97LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rdi, 5LL));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 0LL));
(void)(ache_u_emit_setcc(6LL, ache_v_rcx));
(void)(ache_u_emit_or_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_is_alpha() {
(void)(ache_u_emit_alu_imm32(1LL, ache_v_rdi, 32LL));
(void)(ache_u_emit_add_imm8(ache_v_rdi, -97LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rdi, 25LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(6LL, ache_v_rax));
(void)(ache_u_emit_ret());
}
void ache_u_emit_is_space() {
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rdi, 32LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
(void)(ache_u_emit_cmp_imm8(ache_v_rdi, 9LL));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rcx));
(void)(ache_u_emit_or_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_cmp_imm8(ache_v_rdi, 10LL));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rcx));
(void)(ache_u_emit_or_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_cmp_imm8(ache_v_rdi, 13LL));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rcx));
(void)(ache_u_emit_or_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_case(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_alloc_fn, __attribute__((unused)) bool ache_v_up) {
int64_t ache_v_loop_top = ache_u_label_new(); (void)ache_v_loop_top;
int64_t ache_v_store = ache_u_label_new(); (void)ache_v_store;
int64_t ache_v_finish = ache_u_label_new(); (void)ache_v_finish;
int64_t ache_v_base = 65LL; (void)ache_v_base;
int64_t ache_v_delta = 32LL; (void)ache_v_delta;
if (ache_v_up) {
(void)((ache_v_base = 97LL));
(void)((ache_v_delta = -32LL));
}
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_add_imm8(ache_v_rdi, 1LL));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rax));
(void)(ache_u_label_define(ache_v_loop_top));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rdx, ache_v_rbx, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_jcc(4LL, ache_v_finish));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdx));
(void)(ache_u_emit_add_imm8(ache_v_rax, ((int64_t)((uint64_t)(0LL) - (uint64_t)(ache_v_base)))));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 25LL));
(void)(ache_u_emit_jcc(7LL, ache_v_store));
(void)(ache_u_emit_add_imm8(ache_v_rdx, ache_v_delta));
(void)(ache_u_label_define(ache_v_store));
(void)(ache_u_emit_mov_byte_mem_reg(ache_v_r13, ache_v_rdx));
(void)(ache_u_emit_inc_rr(ache_v_rbx));
(void)(ache_u_emit_inc_rr(ache_v_r13));
(void)(ache_u_emit_jmp(ache_v_loop_top));
(void)(ache_u_label_define(ache_v_finish));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_r13, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r12));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_trim(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_alloc_fn, __attribute__((unused)) int64_t ache_v_memcpy_fn) {
int64_t ache_v_lead = ache_u_label_new(); (void)ache_v_lead;
int64_t ache_v_lead_adv = ache_u_label_new(); (void)ache_v_lead_adv;
int64_t ache_v_trail = ache_u_label_new(); (void)ache_v_trail;
int64_t ache_v_trail_dec = ache_u_label_new(); (void)ache_v_trail_dec;
int64_t ache_v_measure = ache_u_label_new(); (void)ache_v_measure;
int64_t ache_v_copy_label = ache_u_label_new(); (void)ache_v_copy_label;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_label_define(ache_v_lead));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rcx, ache_v_rbx, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 32LL));
(void)(ache_u_emit_jcc(4LL, ache_v_lead_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 9LL));
(void)(ache_u_emit_jcc(4LL, ache_v_lead_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 10LL));
(void)(ache_u_emit_jcc(4LL, ache_v_lead_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 13LL));
(void)(ache_u_emit_jcc(5LL, ache_v_measure));
(void)(ache_u_label_define(ache_v_lead_adv));
(void)(ache_u_emit_inc_rr(ache_v_rbx));
(void)(ache_u_emit_jmp(ache_v_lead));
(void)(ache_u_label_define(ache_v_measure));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rax));
(void)(ache_u_label_define(ache_v_trail));
(void)(ache_u_emit_test_rr(ache_v_r12, ache_v_r12));
(void)(ache_u_emit_jcc(4LL, ache_v_copy_label));
(void)(ache_u_emit_lea_indexed(ache_v_rcx, ache_v_rbx, ache_v_r12, 0LL, -1LL));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rcx, ache_v_rcx, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 32LL));
(void)(ache_u_emit_jcc(4LL, ache_v_trail_dec));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 9LL));
(void)(ache_u_emit_jcc(4LL, ache_v_trail_dec));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 10LL));
(void)(ache_u_emit_jcc(4LL, ache_v_trail_dec));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 13LL));
(void)(ache_u_emit_jcc(5LL, ache_v_copy_label));
(void)(ache_u_label_define(ache_v_trail_dec));
(void)(ache_u_emit_dec_rr(ache_v_r12));
(void)(ache_u_emit_jmp(ache_v_trail));
(void)(ache_u_label_define(ache_v_copy_label));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r12));
(void)(ache_u_emit_add_imm8(ache_v_rdi, 1LL));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r12));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_emit_lea_indexed(ache_v_rcx, ache_v_r13, ache_v_r12, 0LL, 0LL));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_kmp(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_alloc_fn, __attribute__((unused)) int64_t ache_v_mode) {
int64_t ache_v_not_found = ache_u_label_new(); (void)ache_v_not_found;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
int64_t ache_v_build = ache_u_label_new(); (void)ache_v_build;
int64_t ache_v_build_fallback = ache_u_label_new(); (void)ache_v_build_fallback;
int64_t ache_v_build_cmp = ache_u_label_new(); (void)ache_v_build_cmp;
int64_t ache_v_build_store = ache_u_label_new(); (void)ache_v_build_store;
int64_t ache_v_scan_init = ache_u_label_new(); (void)ache_v_scan_init;
int64_t ache_v_scan = ache_u_label_new(); (void)ache_v_scan;
int64_t ache_v_scan_fallback = ache_u_label_new(); (void)ache_v_scan_fallback;
int64_t ache_v_scan_cmp = ache_u_label_new(); (void)ache_v_scan_cmp;
int64_t ache_v_scan_next = ache_u_label_new(); (void)ache_v_scan_next;
int64_t ache_v_measure_n = ache_u_label_new(); (void)ache_v_measure_n;
int64_t ache_v_scan_done = ache_u_label_new(); (void)ache_v_scan_done;
int64_t ache_v_scan_done_count = ache_u_label_new(); (void)ache_v_scan_done_count;
int64_t ache_v_zero = ache_u_label_new(); (void)ache_v_zero;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_push(ache_v_r14));
(void)(ache_u_emit_push(ache_v_r15));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r12));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r14, ache_v_rax));
(void)(ache_u_emit_test_rr(ache_v_r14, ache_v_r14));
(void)(ache_u_emit_jcc(5LL, ache_v_measure_n));
if ((ache_v_mode == 0LL)) {
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_jmp(ache_v_done));
}
else {
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_call(ache_v_strlen_fn));
if ((ache_v_mode == 2LL)) {
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_scan_done));
}
else {
(void)(ache_u_emit_jmp(ache_v_done));
}
}
(void)(ache_u_label_define(ache_v_measure_n));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rax));
(void)(ache_u_emit_cmp_rr(ache_v_r14, ache_v_r13));
if ((ache_v_mode == 2LL)) {
(void)(ache_u_emit_jcc(15LL, ache_v_zero));
}
else {
(void)(ache_u_emit_jcc(15LL, ache_v_not_found));
}
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r14));
(void)(ache_u_emit_shift_imm8(4LL, ache_v_rdi, 3LL));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_rr(ache_v_r15, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_indexed(ache_v_r15, ache_v_rax, 3LL, 0LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_r8, 1LL));
(void)(ache_u_emit_xor_rr(ache_v_r9, ache_v_r9));
(void)(ache_u_label_define(ache_v_build));
(void)(ache_u_emit_cmp_rr(ache_v_r8, ache_v_r14));
(void)(ache_u_emit_jcc(13LL, ache_v_scan_init));
(void)(ache_u_label_define(ache_v_build_fallback));
(void)(ache_u_emit_test_rr(ache_v_r9, ache_v_r9));
(void)(ache_u_emit_jcc(4LL, ache_v_build_cmp));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_r12, ache_v_r8, 0LL, 0LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rcx, ache_v_r12, ache_v_r9, 0LL, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_build_cmp));
(void)(ache_u_emit_mov_load_indexed(ache_v_r9, ache_v_r15, ache_v_r9, 3LL, -8LL));
(void)(ache_u_emit_jmp(ache_v_build_fallback));
(void)(ache_u_label_define(ache_v_build_cmp));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_r12, ache_v_r8, 0LL, 0LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rcx, ache_v_r12, ache_v_r9, 0LL, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(5LL, ache_v_build_store));
(void)(ache_u_emit_inc_rr(ache_v_r9));
(void)(ache_u_label_define(ache_v_build_store));
(void)(ache_u_emit_mov_store_indexed(ache_v_r15, ache_v_r8, 3LL, 0LL, ache_v_r9));
(void)(ache_u_emit_inc_rr(ache_v_r8));
(void)(ache_u_emit_jmp(ache_v_build));
(void)(ache_u_label_define(ache_v_scan_init));
(void)(ache_u_emit_xor_rr(ache_v_r8, ache_v_r8));
(void)(ache_u_emit_xor_rr(ache_v_r9, ache_v_r9));
if ((ache_v_mode == 1LL)) {
(void)(ache_u_emit_mov_imm(ache_v_r10, -1LL));
}
if ((ache_v_mode == 2LL)) {
(void)(ache_u_emit_xor_rr(ache_v_r10, ache_v_r10));
}
(void)(ache_u_label_define(ache_v_scan));
(void)(ache_u_emit_cmp_rr(ache_v_r8, ache_v_r13));
if ((ache_v_mode == 0LL)) {
(void)(ache_u_emit_jcc(13LL, ache_v_not_found));
}
else if ((ache_v_mode == 1LL)) {
(void)(ache_u_emit_jcc(13LL, ache_v_scan_done));
}
else {
(void)(ache_u_emit_jcc(13LL, ache_v_scan_done_count));
}
(void)(ache_u_label_define(ache_v_scan_fallback));
(void)(ache_u_emit_test_rr(ache_v_r9, ache_v_r9));
(void)(ache_u_emit_jcc(4LL, ache_v_scan_cmp));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_r8, 0LL, 0LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rcx, ache_v_r12, ache_v_r9, 0LL, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_scan_cmp));
(void)(ache_u_emit_mov_load_indexed(ache_v_r9, ache_v_r15, ache_v_r9, 3LL, -8LL));
(void)(ache_u_emit_jmp(ache_v_scan_fallback));
(void)(ache_u_label_define(ache_v_scan_cmp));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_r8, 0LL, 0LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rcx, ache_v_r12, ache_v_r9, 0LL, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(5LL, ache_v_scan_next));
(void)(ache_u_emit_inc_rr(ache_v_r9));
(void)(ache_u_emit_cmp_rr(ache_v_r9, ache_v_r14));
(void)(ache_u_emit_jcc(5LL, ache_v_scan_next));
if ((ache_v_mode == 0LL)) {
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r8));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_sub_rr(ache_v_rax, ache_v_r14));
(void)(ache_u_emit_jmp(ache_v_done));
}
else if ((ache_v_mode == 1LL)) {
(void)(ache_u_emit_mov_rr(ache_v_r10, ache_v_r8));
(void)(ache_u_emit_inc_rr(ache_v_r10));
(void)(ache_u_emit_sub_rr(ache_v_r10, ache_v_r14));
(void)(ache_u_emit_mov_load_indexed(ache_v_r9, ache_v_r15, ache_v_r9, 3LL, -8LL));
}
else {
(void)(ache_u_emit_inc_rr(ache_v_r10));
(void)(ache_u_emit_xor_rr(ache_v_r9, ache_v_r9));
}
(void)(ache_u_label_define(ache_v_scan_next));
(void)(ache_u_emit_inc_rr(ache_v_r8));
(void)(ache_u_emit_jmp(ache_v_scan));
if ((ache_v_mode == 1LL)) {
(void)(ache_u_label_define(ache_v_scan_done));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r10));
(void)(ache_u_emit_jmp(ache_v_done));
}
if ((ache_v_mode == 2LL)) {
(void)(ache_u_label_define(ache_v_zero));
(void)(ache_u_emit_xor_rr(ache_v_r10, ache_v_r10));
(void)(ache_u_label_define(ache_v_scan_done_count));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r10));
(void)(ache_u_label_define(ache_v_scan_done));
}
else {
(void)(ache_u_label_define(ache_v_not_found));
(void)(ache_u_emit_mov_imm(ache_v_rax, -1LL));
(void)(ache_u_label_define(ache_v_done));
}
(void)(ache_u_emit_pop(ache_v_r15));
(void)(ache_u_emit_pop(ache_v_r14));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_index_of(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_alloc_fn) {
(void)(ache_u_emit_kmp(ache_v_strlen_fn, ache_v_alloc_fn, 0LL));
}
void ache_u_emit_contains(__attribute__((unused)) int64_t ache_v_index_of_fn) {
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_call(ache_v_index_of_fn));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(13LL, ache_v_rax));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_index_of_from(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_index_of_fn, __attribute__((unused)) int64_t ache_v_trap_oob) {
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rdx));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_cmp_rr(ache_v_r13, ache_v_rax));
(void)(ache_u_emit_jcc(7LL, ache_v_trap_oob));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r12));
(void)(ache_u_emit_call(ache_v_index_of_fn));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_done));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_r13));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_last_index_of(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_alloc_fn) {
(void)(ache_u_emit_kmp(ache_v_strlen_fn, ache_v_alloc_fn, 1LL));
}
void ache_u_emit_count(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_alloc_fn) {
(void)(ache_u_emit_kmp(ache_v_strlen_fn, ache_v_alloc_fn, 2LL));
}
void ache_u_emit_repeat(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_alloc_fn, __attribute__((unused)) int64_t ache_v_memcpy_fn, __attribute__((unused)) int64_t ache_v_trap_too_large, __attribute__((unused)) int64_t ache_v_empty_str) {
int64_t ache_v_empty_result = ache_u_label_new(); (void)ache_v_empty_result;
int64_t ache_v_copy_loop = ache_u_label_new(); (void)ache_v_copy_loop;
int64_t ache_v_finish = ache_u_label_new(); (void)ache_v_finish;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_push(ache_v_r14));
(void)(ache_u_emit_push(ache_v_r15));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rax));
(void)(ache_u_emit_test_rr(ache_v_r13, ache_v_r13));
(void)(ache_u_emit_jcc(4LL, ache_v_empty_result));
(void)(ache_u_emit_test_rr(ache_v_r12, ache_v_r12));
(void)(ache_u_emit_jcc(14LL, ache_v_empty_result));
(void)(ache_u_emit_mov_imm64(ache_v_rax, 0xFFFFFFFELL, 0x7FFFFFFFLL));
(void)(ache_u_emit_xor_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_div_rr(ache_v_r13));
(void)(ache_u_emit_cmp_rr(ache_v_r12, ache_v_rax));
(void)(ache_u_emit_jcc(15LL, ache_v_trap_too_large));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r13));
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_r12));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_add_imm8(ache_v_rdi, 1LL));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_rr(ache_v_r14, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_r15, ache_v_r15));
(void)(ache_u_label_define(ache_v_copy_loop));
(void)(ache_u_emit_cmp_rr(ache_v_r15, ache_v_r12));
(void)(ache_u_emit_jcc(13LL, ache_v_finish));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r15));
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_r13));
(void)(ache_u_emit_lea_indexed(ache_v_rdi, ache_v_r14, ache_v_rax, 0LL, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r13));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_emit_inc_rr(ache_v_r15));
(void)(ache_u_emit_jmp(ache_v_copy_loop));
(void)(ache_u_label_define(ache_v_finish));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r12));
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_r13));
(void)(ache_u_emit_lea_indexed(ache_v_rcx, ache_v_r14, ache_v_rax, 0LL, 0LL));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r14));
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_empty_result));
(void)(ache_u_emit_lea_rip(ache_v_rax, ache_v_empty_str));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_pop(ache_v_r15));
(void)(ache_u_emit_pop(ache_v_r14));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_trim_chars(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_alloc_fn, __attribute__((unused)) int64_t ache_v_memcpy_fn) {
int64_t ache_v_mark = ache_u_label_new(); (void)ache_v_mark;
int64_t ache_v_lead = ache_u_label_new(); (void)ache_v_lead;
int64_t ache_v_measure = ache_u_label_new(); (void)ache_v_measure;
int64_t ache_v_trail = ache_u_label_new(); (void)ache_v_trail;
int64_t ache_v_trail_dec = ache_u_label_new(); (void)ache_v_trail_dec;
int64_t ache_v_copy_label = ache_u_label_new(); (void)ache_v_copy_label;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_push(ache_v_r14));
(void)(ache_u_emit_push(ache_v_r15));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rsi));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 256LL));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rax));
(void)(ache_u_label_define(ache_v_mark));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rcx, ache_v_r12, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_lead));
(void)(ache_u_emit_lea_indexed(ache_v_rax, ache_v_r13, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rax, 1LL));
(void)(ache_u_emit_inc_rr(ache_v_r12));
(void)(ache_u_emit_jmp(ache_v_mark));
(void)(ache_u_label_define(ache_v_lead));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rcx, ache_v_rbx, 0LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_r13, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_measure));
(void)(ache_u_emit_inc_rr(ache_v_rbx));
(void)(ache_u_emit_jmp(ache_v_lead));
(void)(ache_u_label_define(ache_v_measure));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r14, ache_v_rax));
(void)(ache_u_label_define(ache_v_trail));
(void)(ache_u_emit_test_rr(ache_v_r14, ache_v_r14));
(void)(ache_u_emit_jcc(4LL, ache_v_copy_label));
(void)(ache_u_emit_lea_indexed(ache_v_rcx, ache_v_rbx, ache_v_r14, 0LL, -1LL));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rcx, ache_v_rcx, 0LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_r13, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_copy_label));
(void)(ache_u_label_define(ache_v_trail_dec));
(void)(ache_u_emit_dec_rr(ache_v_r14));
(void)(ache_u_emit_jmp(ache_v_trail));
(void)(ache_u_label_define(ache_v_copy_label));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r14));
(void)(ache_u_emit_add_imm8(ache_v_rdi, 1LL));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_rr(ache_v_r15, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r15));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r14));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_emit_lea_indexed(ache_v_rcx, ache_v_r15, ache_v_r14, 0LL, 0LL));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r15));
(void)(ache_u_emit_pop(ache_v_r15));
(void)(ache_u_emit_pop(ache_v_r14));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_pad(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_alloc_fn, __attribute__((unused)) int64_t ache_v_memcpy_fn, __attribute__((unused)) int64_t ache_v_trap_empty, __attribute__((unused)) int64_t ache_v_trap_large, __attribute__((unused)) bool ache_v_left) {
int64_t ache_v_return_s = ache_u_label_new(); (void)ache_v_return_s;
int64_t ache_v_fill = ache_u_label_new(); (void)ache_v_fill;
int64_t ache_v_fill_done = ache_u_label_new(); (void)ache_v_fill_done;
int64_t ache_v_finish = ache_u_label_new(); (void)ache_v_finish;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_push(ache_v_r14));
(void)(ache_u_emit_push(ache_v_r15));
(void)(ache_u_emit_sub_rsp(16LL));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rdx));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r14, ache_v_rax));
(void)(ache_u_emit_cmp_rr(ache_v_r12, ache_v_r14));
(void)(ache_u_emit_jcc(14LL, ache_v_return_s));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r13));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r15, ache_v_rax));
(void)(ache_u_emit_test_rr(ache_v_r15, ache_v_r15));
(void)(ache_u_emit_jcc(4LL, ache_v_trap_empty));
(void)(ache_u_emit_mov_imm64(ache_v_rax, 0xFFFFFFFFLL, 0x3FFFFFFFLL));
(void)(ache_u_emit_cmp_rr(ache_v_r12, ache_v_rax));
(void)(ache_u_emit_jcc(15LL, ache_v_trap_large));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r12));
(void)(ache_u_emit_sub_rr(ache_v_rax, ache_v_r14));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 8LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r12));
(void)(ache_u_emit_add_imm8(ache_v_rdi, 1LL));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 0LL, ache_v_rax));
if (ache_v_left) {
(void)(ache_u_emit_mov_rr(ache_v_r8, ache_v_rax));
}
else {
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r14));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_emit_mov_load_mem(ache_v_r8, ache_v_rsp, 0LL));
(void)(ache_u_emit_add_rr(ache_v_r8, ache_v_r14));
}
(void)(ache_u_emit_mov_load_mem(ache_v_r9, ache_v_rsp, 8LL));
(void)(ache_u_emit_xor_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_label_define(ache_v_fill));
(void)(ache_u_emit_cmp_rr(ache_v_rcx, ache_v_r9));
(void)(ache_u_emit_jcc(13LL, ache_v_fill_done));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_xor_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_div_rr(ache_v_r15));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_r13, ache_v_rdx, 0LL, 0LL));
(void)(ache_u_emit_lea_indexed(ache_v_rdx, ache_v_r8, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_mov_byte_mem_reg(ache_v_rdx, ache_v_rax));
(void)(ache_u_emit_inc_rr(ache_v_rcx));
(void)(ache_u_emit_jmp(ache_v_fill));
(void)(ache_u_label_define(ache_v_fill_done));
if (ache_v_left) {
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rsp, 0LL));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_r9));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r14));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
}
(void)(ache_u_label_define(ache_v_finish));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 0LL));
(void)(ache_u_emit_lea_indexed(ache_v_rcx, ache_v_rcx, ache_v_r12, 0LL, 0LL));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 0LL));
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_return_s));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rbx));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_add_rsp(16LL));
(void)(ache_u_emit_pop(ache_v_r15));
(void)(ache_u_emit_pop(ache_v_r14));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_replace(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_alloc_fn, __attribute__((unused)) int64_t ache_v_memcpy_fn, __attribute__((unused)) int64_t ache_v_trap_large) {
int64_t ache_v_return_s = ache_u_label_new(); (void)ache_v_return_s;
int64_t ache_v_no_hits = ache_u_label_new(); (void)ache_v_no_hits;
int64_t ache_v_build = ache_u_label_new(); (void)ache_v_build;
int64_t ache_v_build_fallback = ache_u_label_new(); (void)ache_v_build_fallback;
int64_t ache_v_build_cmp = ache_u_label_new(); (void)ache_v_build_cmp;
int64_t ache_v_build_store = ache_u_label_new(); (void)ache_v_build_store;
int64_t ache_v_scan1_init = ache_u_label_new(); (void)ache_v_scan1_init;
int64_t ache_v_scan1 = ache_u_label_new(); (void)ache_v_scan1;
int64_t ache_v_scan1_fallback = ache_u_label_new(); (void)ache_v_scan1_fallback;
int64_t ache_v_scan1_cmp = ache_u_label_new(); (void)ache_v_scan1_cmp;
int64_t ache_v_scan1_next = ache_u_label_new(); (void)ache_v_scan1_next;
int64_t ache_v_sizing = ache_u_label_new(); (void)ache_v_sizing;
int64_t ache_v_size_compute = ache_u_label_new(); (void)ache_v_size_compute;
int64_t ache_v_copy_all = ache_u_label_new(); (void)ache_v_copy_all;
int64_t ache_v_scan2_init = ache_u_label_new(); (void)ache_v_scan2_init;
int64_t ache_v_scan2 = ache_u_label_new(); (void)ache_v_scan2;
int64_t ache_v_scan2_fallback = ache_u_label_new(); (void)ache_v_scan2_fallback;
int64_t ache_v_scan2_cmp = ache_u_label_new(); (void)ache_v_scan2_cmp;
int64_t ache_v_scan2_next = ache_u_label_new(); (void)ache_v_scan2_next;
int64_t ache_v_tail = ache_u_label_new(); (void)ache_v_tail;
int64_t ache_v_finish = ache_u_label_new(); (void)ache_v_finish;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_push(ache_v_r14));
(void)(ache_u_emit_push(ache_v_r15));
(void)(ache_u_emit_sub_rsp(80LL));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rdx));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r12));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r14, ache_v_rax));
(void)(ache_u_emit_test_rr(ache_v_r14, ache_v_r14));
(void)(ache_u_emit_jcc(4LL, ache_v_return_s));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r13));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 8LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 16LL, ache_v_rax));
(void)(ache_u_emit_cmp_rr(ache_v_r14, ache_v_rax));
(void)(ache_u_emit_jcc(15LL, ache_v_no_hits));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r14));
(void)(ache_u_emit_shift_imm8(4LL, ache_v_rdi, 3LL));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_rr(ache_v_r15, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_indexed(ache_v_r15, ache_v_rax, 3LL, 0LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_r8, 1LL));
(void)(ache_u_emit_xor_rr(ache_v_r9, ache_v_r9));
(void)(ache_u_label_define(ache_v_build));
(void)(ache_u_emit_cmp_rr(ache_v_r8, ache_v_r14));
(void)(ache_u_emit_jcc(13LL, ache_v_scan1_init));
(void)(ache_u_label_define(ache_v_build_fallback));
(void)(ache_u_emit_test_rr(ache_v_r9, ache_v_r9));
(void)(ache_u_emit_jcc(4LL, ache_v_build_cmp));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_r12, ache_v_r8, 0LL, 0LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rcx, ache_v_r12, ache_v_r9, 0LL, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_build_cmp));
(void)(ache_u_emit_mov_load_indexed(ache_v_r9, ache_v_r15, ache_v_r9, 3LL, -8LL));
(void)(ache_u_emit_jmp(ache_v_build_fallback));
(void)(ache_u_label_define(ache_v_build_cmp));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_r12, ache_v_r8, 0LL, 0LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rcx, ache_v_r12, ache_v_r9, 0LL, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(5LL, ache_v_build_store));
(void)(ache_u_emit_inc_rr(ache_v_r9));
(void)(ache_u_label_define(ache_v_build_store));
(void)(ache_u_emit_mov_store_indexed(ache_v_r15, ache_v_r8, 3LL, 0LL, ache_v_r9));
(void)(ache_u_emit_inc_rr(ache_v_r8));
(void)(ache_u_emit_jmp(ache_v_build));
(void)(ache_u_label_define(ache_v_scan1_init));
(void)(ache_u_emit_xor_rr(ache_v_r8, ache_v_r8));
(void)(ache_u_emit_xor_rr(ache_v_r9, ache_v_r9));
(void)(ache_u_emit_xor_rr(ache_v_r10, ache_v_r10));
(void)(ache_u_label_define(ache_v_scan1));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 16LL));
(void)(ache_u_emit_cmp_rr(ache_v_r8, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_sizing));
(void)(ache_u_label_define(ache_v_scan1_fallback));
(void)(ache_u_emit_test_rr(ache_v_r9, ache_v_r9));
(void)(ache_u_emit_jcc(4LL, ache_v_scan1_cmp));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_r8, 0LL, 0LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rcx, ache_v_r12, ache_v_r9, 0LL, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_scan1_cmp));
(void)(ache_u_emit_mov_load_indexed(ache_v_r9, ache_v_r15, ache_v_r9, 3LL, -8LL));
(void)(ache_u_emit_jmp(ache_v_scan1_fallback));
(void)(ache_u_label_define(ache_v_scan1_cmp));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_r8, 0LL, 0LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rcx, ache_v_r12, ache_v_r9, 0LL, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(5LL, ache_v_scan1_next));
(void)(ache_u_emit_inc_rr(ache_v_r9));
(void)(ache_u_emit_cmp_rr(ache_v_r9, ache_v_r14));
(void)(ache_u_emit_jcc(5LL, ache_v_scan1_next));
(void)(ache_u_emit_inc_rr(ache_v_r10));
(void)(ache_u_emit_xor_rr(ache_v_r9, ache_v_r9));
(void)(ache_u_label_define(ache_v_scan1_next));
(void)(ache_u_emit_inc_rr(ache_v_r8));
(void)(ache_u_emit_jmp(ache_v_scan1));
(void)(ache_u_label_define(ache_v_no_hits));
(void)(ache_u_emit_xor_rr(ache_v_r10, ache_v_r10));
(void)(ache_u_label_define(ache_v_sizing));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 24LL, ache_v_r10));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 8LL));
(void)(ache_u_emit_cmp_rr(ache_v_rcx, ache_v_r14));
(void)(ache_u_emit_jcc(14LL, ache_v_size_compute));
(void)(ache_u_emit_mov_imm64(ache_v_rax, 0xFFFFFFFFLL, 0xFFFFFFFFLL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rsp, 16LL));
(void)(ache_u_emit_sub_rr(ache_v_rax, ache_v_rdx));
(void)(ache_u_emit_add_imm8(ache_v_rax, -1LL));
(void)(ache_u_emit_sub_rr(ache_v_rcx, ache_v_r14));
(void)(ache_u_emit_xor_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_div_rr(ache_v_rcx));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rsp, 24LL));
(void)(ache_u_emit_cmp_rr(ache_v_rdx, ache_v_rax));
(void)(ache_u_emit_jcc(7LL, ache_v_trap_large));
(void)(ache_u_label_define(ache_v_size_compute));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 24LL));
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_r14));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 16LL));
(void)(ache_u_emit_sub_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 24LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rsp, 8LL));
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_rdx));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 40LL, ache_v_rcx));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rcx));
(void)(ache_u_emit_add_imm8(ache_v_rdi, 1LL));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 32LL, ache_v_rax));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 24LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_copy_all));
(void)(ache_u_label_define(ache_v_scan2_init));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 48LL, ache_v_rax));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 56LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_r8, ache_v_r8));
(void)(ache_u_emit_xor_rr(ache_v_r9, ache_v_r9));
(void)(ache_u_label_define(ache_v_scan2));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 16LL));
(void)(ache_u_emit_cmp_rr(ache_v_r8, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_tail));
(void)(ache_u_label_define(ache_v_scan2_fallback));
(void)(ache_u_emit_test_rr(ache_v_r9, ache_v_r9));
(void)(ache_u_emit_jcc(4LL, ache_v_scan2_cmp));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_r8, 0LL, 0LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rcx, ache_v_r12, ache_v_r9, 0LL, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_scan2_cmp));
(void)(ache_u_emit_mov_load_indexed(ache_v_r9, ache_v_r15, ache_v_r9, 3LL, -8LL));
(void)(ache_u_emit_jmp(ache_v_scan2_fallback));
(void)(ache_u_label_define(ache_v_scan2_cmp));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_r8, 0LL, 0LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rcx, ache_v_r12, ache_v_r9, 0LL, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(5LL, ache_v_scan2_next));
(void)(ache_u_emit_inc_rr(ache_v_r9));
(void)(ache_u_emit_cmp_rr(ache_v_r9, ache_v_r14));
(void)(ache_u_emit_jcc(5LL, ache_v_scan2_next));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 64LL, ache_v_r8));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r8));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_sub_rr(ache_v_rax, ache_v_r14));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 56LL));
(void)(ache_u_emit_sub_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 72LL, ache_v_rax));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rsp, 32LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 48LL));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rcx));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 56LL));
(void)(ache_u_emit_add_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_rax));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 48LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 72LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 48LL, ache_v_rax));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rsp, 32LL));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r13));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rsp, 8LL));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 48LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 8LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 48LL, ache_v_rax));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 64LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 56LL, ache_v_rax));
(void)(ache_u_emit_mov_load_mem(ache_v_r8, ache_v_rsp, 64LL));
(void)(ache_u_emit_xor_rr(ache_v_r9, ache_v_r9));
(void)(ache_u_label_define(ache_v_scan2_next));
(void)(ache_u_emit_inc_rr(ache_v_r8));
(void)(ache_u_emit_jmp(ache_v_scan2));
(void)(ache_u_label_define(ache_v_tail));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rsp, 32LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 48LL));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rcx));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 56LL));
(void)(ache_u_emit_add_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rsp, 16LL));
(void)(ache_u_emit_sub_rr(ache_v_rdx, ache_v_rcx));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_emit_jmp(ache_v_finish));
(void)(ache_u_label_define(ache_v_copy_all));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rsp, 32LL));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rsp, 16LL));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_label_define(ache_v_finish));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 32LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 40LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 32LL));
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_return_s));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rbx));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_add_rsp(80LL));
(void)(ache_u_emit_pop(ache_v_r15));
(void)(ache_u_emit_pop(ache_v_r14));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_path_join(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_alloc_fn, __attribute__((unused)) int64_t ache_v_memcpy_fn, __attribute__((unused)) int64_t ache_v_trap_oom) {
int64_t ache_v_return_b = ache_u_label_new(); (void)ache_v_return_b;
int64_t ache_v_trim_loop = ache_u_label_new(); (void)ache_v_trim_loop;
int64_t ache_v_trim_done = ache_u_label_new(); (void)ache_v_trim_done;
int64_t ache_v_dup_a = ache_u_label_new(); (void)ache_v_dup_a;
int64_t ache_v_finish = ache_u_label_new(); (void)ache_v_finish;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_push(ache_v_r14));
(void)(ache_u_emit_push(ache_v_r15));
(void)(ache_u_emit_sub_rsp(16LL));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rsi));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_r12, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 47LL));
(void)(ache_u_emit_jcc(4LL, ache_v_return_b));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rax));
(void)(ache_u_label_define(ache_v_trim_loop));
(void)(ache_u_emit_cmp_imm8(ache_v_r13, 1LL));
(void)(ache_u_emit_jcc(14LL, ache_v_trim_done));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_r13));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 47LL));
(void)(ache_u_emit_jcc(5LL, ache_v_trim_done));
(void)(ache_u_emit_dec_rr(ache_v_r13));
(void)(ache_u_emit_jmp(ache_v_trim_loop));
(void)(ache_u_label_define(ache_v_trim_done));
(void)(ache_u_emit_test_rr(ache_v_r13, ache_v_r13));
(void)(ache_u_emit_jcc(4LL, ache_v_return_b));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_r12, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_dup_a));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r12));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r14, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_r13));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 47LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(5LL, ache_v_rax));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 0LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r13));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_jcc(2LL, ache_v_trap_oom));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_r14));
(void)(ache_u_emit_jcc(2LL, ache_v_trap_oom));
(void)(ache_u_emit_add_imm8(ache_v_rdi, 1LL));
(void)(ache_u_emit_jcc(2LL, ache_v_trap_oom));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_rr(ache_v_r15, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r15));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r13));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_finish));
(void)(ache_u_emit_lea_indexed(ache_v_rcx, ache_v_r15, ache_v_r13, 0LL, 0LL));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 47LL));
(void)(ache_u_label_define(ache_v_finish));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 0LL));
(void)(ache_u_emit_lea_indexed(ache_v_rdi, ache_v_r15, ache_v_r13, 0LL, 0LL));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r12));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r14));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 0LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_r13));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_r14));
(void)(ache_u_emit_lea_indexed(ache_v_rcx, ache_v_r15, ache_v_rax, 0LL, 0LL));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r15));
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_dup_a));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r13));
(void)(ache_u_emit_add_imm8(ache_v_rdi, 1LL));
(void)(ache_u_emit_jcc(2LL, ache_v_trap_oom));
(void)(ache_u_emit_call(ache_v_alloc_fn));
(void)(ache_u_emit_mov_rr(ache_v_r15, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r15));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r13));
(void)(ache_u_emit_call(ache_v_memcpy_fn));
(void)(ache_u_emit_lea_indexed(ache_v_rcx, ache_v_r15, ache_v_r13, 0LL, 0LL));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r15));
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_return_b));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r12));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_add_rsp(16LL));
(void)(ache_u_emit_pop(ache_v_r15));
(void)(ache_u_emit_pop(ache_v_r14));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_path_dir(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_slice_fn) {
int64_t ache_v_trim_loop = ache_u_label_new(); (void)ache_v_trim_loop;
int64_t ache_v_trimmed = ache_u_label_new(); (void)ache_v_trimmed;
int64_t ache_v_scan = ache_u_label_new(); (void)ache_v_scan;
int64_t ache_v_scanned = ache_u_label_new(); (void)ache_v_scanned;
int64_t ache_v_shrink = ache_u_label_new(); (void)ache_v_shrink;
int64_t ache_v_shrunk = ache_u_label_new(); (void)ache_v_shrunk;
int64_t ache_v_root = ache_u_label_new(); (void)ache_v_root;
int64_t ache_v_empty = ache_u_label_new(); (void)ache_v_empty;
int64_t ache_v_finish = ache_u_label_new(); (void)ache_v_finish;
int64_t ache_v_slice_it = ache_u_label_new(); (void)ache_v_slice_it;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rax));
(void)(ache_u_label_define(ache_v_trim_loop));
(void)(ache_u_emit_test_rr(ache_v_r13, ache_v_r13));
(void)(ache_u_emit_jcc(4LL, ache_v_trimmed));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_r13));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 47LL));
(void)(ache_u_emit_jcc(5LL, ache_v_trimmed));
(void)(ache_u_emit_dec_rr(ache_v_r13));
(void)(ache_u_emit_jmp(ache_v_trim_loop));
(void)(ache_u_label_define(ache_v_trimmed));
(void)(ache_u_emit_test_rr(ache_v_r13, ache_v_r13));
(void)(ache_u_emit_jcc(5LL, ache_v_scan));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rbx, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 47LL));
(void)(ache_u_emit_jcc(4LL, ache_v_root));
(void)(ache_u_emit_jmp(ache_v_empty));
(void)(ache_u_label_define(ache_v_scan));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_r13));
(void)(ache_u_label_define(ache_v_scanned));
(void)(ache_u_emit_test_rr(ache_v_r12, ache_v_r12));
(void)(ache_u_emit_jcc(4LL, ache_v_empty));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_r12));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 47LL));
(void)(ache_u_emit_jcc(4LL, ache_v_shrink));
(void)(ache_u_emit_dec_rr(ache_v_r12));
(void)(ache_u_emit_jmp(ache_v_scanned));
(void)(ache_u_label_define(ache_v_shrink));
(void)(ache_u_emit_dec_rr(ache_v_r12));
(void)(ache_u_label_define(ache_v_shrunk));
(void)(ache_u_emit_cmp_imm8(ache_v_r12, 1LL));
(void)(ache_u_emit_jcc(14LL, ache_v_finish));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_r12));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 47LL));
(void)(ache_u_emit_jcc(5LL, ache_v_finish));
(void)(ache_u_emit_dec_rr(ache_v_r12));
(void)(ache_u_emit_jmp(ache_v_shrunk));
(void)(ache_u_label_define(ache_v_root));
(void)(ache_u_emit_mov_imm32(ache_v_r12, 1LL));
(void)(ache_u_emit_jmp(ache_v_finish));
(void)(ache_u_label_define(ache_v_empty));
(void)(ache_u_emit_xor_rr(ache_v_r12, ache_v_r12));
(void)(ache_u_label_define(ache_v_finish));
(void)(ache_u_emit_test_rr(ache_v_r12, ache_v_r12));
(void)(ache_u_emit_jcc(5LL, ache_v_slice_it));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rbx, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 47LL));
(void)(ache_u_emit_jcc(5LL, ache_v_slice_it));
(void)(ache_u_emit_mov_imm32(ache_v_r12, 1LL));
(void)(ache_u_label_define(ache_v_slice_it));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_xor_rr(ache_v_rsi, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r12));
(void)(ache_u_emit_call(ache_v_slice_fn));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_path_base(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_slice_fn) {
int64_t ache_v_trim_loop = ache_u_label_new(); (void)ache_v_trim_loop;
int64_t ache_v_trimmed = ache_u_label_new(); (void)ache_v_trimmed;
int64_t ache_v_scan = ache_u_label_new(); (void)ache_v_scan;
int64_t ache_v_finish = ache_u_label_new(); (void)ache_v_finish;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rax));
(void)(ache_u_label_define(ache_v_trim_loop));
(void)(ache_u_emit_test_rr(ache_v_r12, ache_v_r12));
(void)(ache_u_emit_jcc(4LL, ache_v_trimmed));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_r12));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 47LL));
(void)(ache_u_emit_jcc(5LL, ache_v_trimmed));
(void)(ache_u_emit_dec_rr(ache_v_r12));
(void)(ache_u_emit_jmp(ache_v_trim_loop));
(void)(ache_u_label_define(ache_v_trimmed));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_r12));
(void)(ache_u_label_define(ache_v_scan));
(void)(ache_u_emit_test_rr(ache_v_r13, ache_v_r13));
(void)(ache_u_emit_jcc(4LL, ache_v_finish));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_r13));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 47LL));
(void)(ache_u_emit_jcc(4LL, ache_v_finish));
(void)(ache_u_emit_dec_rr(ache_v_r13));
(void)(ache_u_emit_jmp(ache_v_scan));
(void)(ache_u_label_define(ache_v_finish));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r12));
(void)(ache_u_emit_call(ache_v_slice_fn));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_path_ext_stem(__attribute__((unused)) int64_t ache_v_strlen_fn, __attribute__((unused)) int64_t ache_v_slice_fn, __attribute__((unused)) bool ache_v_stem) {
int64_t ache_v_trim_loop = ache_u_label_new(); (void)ache_v_trim_loop;
int64_t ache_v_trimmed = ache_u_label_new(); (void)ache_v_trimmed;
int64_t ache_v_base_loop = ache_u_label_new(); (void)ache_v_base_loop;
int64_t ache_v_base_done = ache_u_label_new(); (void)ache_v_base_done;
int64_t ache_v_dots_loop = ache_u_label_new(); (void)ache_v_dots_loop;
int64_t ache_v_dots_done = ache_u_label_new(); (void)ache_v_dots_done;
int64_t ache_v_dot_loop = ache_u_label_new(); (void)ache_v_dot_loop;
int64_t ache_v_has_dot = ache_u_label_new(); (void)ache_v_has_dot;
int64_t ache_v_no_dot = ache_u_label_new(); (void)ache_v_no_dot;
int64_t ache_v_finish = ache_u_label_new(); (void)ache_v_finish;
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_push(ache_v_r14));
(void)(ache_u_emit_push(ache_v_r15));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_call(ache_v_strlen_fn));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rax));
(void)(ache_u_label_define(ache_v_trim_loop));
(void)(ache_u_emit_test_rr(ache_v_r12, ache_v_r12));
(void)(ache_u_emit_jcc(4LL, ache_v_trimmed));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_r12));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 47LL));
(void)(ache_u_emit_jcc(5LL, ache_v_trimmed));
(void)(ache_u_emit_dec_rr(ache_v_r12));
(void)(ache_u_emit_jmp(ache_v_trim_loop));
(void)(ache_u_label_define(ache_v_trimmed));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_r12));
(void)(ache_u_label_define(ache_v_base_loop));
(void)(ache_u_emit_test_rr(ache_v_r13, ache_v_r13));
(void)(ache_u_emit_jcc(4LL, ache_v_base_done));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_r13));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 47LL));
(void)(ache_u_emit_jcc(4LL, ache_v_base_done));
(void)(ache_u_emit_dec_rr(ache_v_r13));
(void)(ache_u_emit_jmp(ache_v_base_loop));
(void)(ache_u_label_define(ache_v_base_done));
(void)(ache_u_emit_mov_rr(ache_v_r14, ache_v_r13));
(void)(ache_u_label_define(ache_v_dots_loop));
(void)(ache_u_emit_cmp_rr(ache_v_r14, ache_v_r12));
(void)(ache_u_emit_jcc(13LL, ache_v_dots_done));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_r14, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 46LL));
(void)(ache_u_emit_jcc(5LL, ache_v_dots_done));
(void)(ache_u_emit_inc_rr(ache_v_r14));
(void)(ache_u_emit_jmp(ache_v_dots_loop));
(void)(ache_u_label_define(ache_v_dots_done));
(void)(ache_u_emit_mov_rr(ache_v_r15, ache_v_r12));
(void)(ache_u_label_define(ache_v_dot_loop));
(void)(ache_u_emit_cmp_rr(ache_v_r15, ache_v_r14));
(void)(ache_u_emit_jcc(14LL, ache_v_no_dot));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_r15));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rbx, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 46LL));
(void)(ache_u_emit_jcc(4LL, ache_v_has_dot));
(void)(ache_u_emit_dec_rr(ache_v_r15));
(void)(ache_u_emit_jmp(ache_v_dot_loop));
(void)(ache_u_label_define(ache_v_has_dot));
(void)(ache_u_emit_dec_rr(ache_v_r15));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
if (ache_v_stem) {
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r15));
}
else {
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r15));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r12));
}
(void)(ache_u_emit_call(ache_v_slice_fn));
(void)(ache_u_emit_jmp(ache_v_finish));
(void)(ache_u_label_define(ache_v_no_dot));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
if (ache_v_stem) {
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r13));
}
else {
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r12));
}
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r12));
(void)(ache_u_emit_call(ache_v_slice_fn));
(void)(ache_u_label_define(ache_v_finish));
(void)(ache_u_emit_pop(ache_v_r15));
(void)(ache_u_emit_pop(ache_v_r14));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
void ache_u_emit_stat_probe(__attribute__((unused)) int64_t ache_v_kind) {
int64_t ache_v_fail = ache_u_label_new(); (void)ache_v_fail;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_sub_rsp(144LL));
(void)(ache_u_emit_lea_mem(ache_v_rsi, ache_v_rsp, 0LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 4LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_fail));
if ((ache_v_kind == 0LL)) {
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
}
else {
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 24LL));
(void)(ache_u_emit_alu_imm32(4LL, ache_v_rax, 0xF000LL));
if ((ache_v_kind == 3LL)) {
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, 0x8000LL));
(void)(ache_u_emit_jcc(5LL, ache_v_fail));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 48LL));
}
else {
if ((ache_v_kind == 1LL)) {
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, 0x4000LL));
}
else {
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, 0x8000LL));
}
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
}
}
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_fail));
if ((ache_v_kind == 3LL)) {
(void)(ache_u_emit_mov_imm(ache_v_rax, -1LL));
}
else {
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
}
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_add_rsp(144LL));
(void)(ache_u_emit_ret());
}
void ache_u_emit_fs_op(__attribute__((unused)) int64_t ache_v_kind) {
int64_t ache_v_fail = ache_u_label_new(); (void)ache_v_fail;
if ((ache_v_kind == 0LL)) {
(void)(ache_u_emit_mov_imm32(ache_v_rsi, 511LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 83LL));
(void)(ache_u_emit_syscall());
}
else {
if ((ache_v_kind == 1LL)) {
(void)(ache_u_emit_mov_imm32(ache_v_rax, 87LL));
(void)(ache_u_emit_syscall());
}
else {
(void)(ache_u_emit_sub_rsp(144LL));
if ((ache_v_kind == 2LL)) {
(void)(ache_u_emit_mov_rr(ache_v_r8, ache_v_rsi));
(void)(ache_u_emit_lea_mem(ache_v_rsi, ache_v_rsp, 0LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 6LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_fail));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 24LL));
(void)(ache_u_emit_alu_imm32(4LL, ache_v_rax, 0xF000LL));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, 0x4000LL));
(void)(ache_u_emit_jcc(4LL, ache_v_fail));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r8));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 82LL));
(void)(ache_u_emit_syscall());
}
else {
(void)(ache_u_emit_lea_mem(ache_v_rsi, ache_v_rsp, 0LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 4LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_fail));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rsp, 24LL));
(void)(ache_u_emit_alu_imm32(4LL, ache_v_rcx, 0xFFFLL));
(void)(ache_u_emit_alu_imm32(1LL, ache_v_rcx, 73LL));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 90LL));
(void)(ache_u_emit_syscall());
}
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
(void)(ache_u_emit_add_rsp(144LL));
(void)(ache_u_emit_ret());
(void)(ache_u_label_define(ache_v_fail));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_add_rsp(144LL));
(void)(ache_u_emit_ret());
}
}
if (((ache_v_kind == 0LL) || (ache_v_kind == 1LL))) {
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
(void)(ache_u_emit_ret());
}
}
void ache_u_emit_clock_ms(__attribute__((unused)) int64_t ache_v_clock, __attribute__((unused)) int64_t ache_v_trap_fail, __attribute__((unused)) int64_t ache_v_trap_range) {
(void)(ache_u_emit_sub_rsp(16LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, ache_v_clock));
(void)(ache_u_emit_lea_mem(ache_v_rsi, ache_v_rsp, 0LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 228LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_trap_fail));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 0LL));
(void)(ache_u_emit_mov_imm(ache_v_rcx, 9223372036854774LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(15LL, ache_v_trap_range));
if ((ache_v_clock == 0LL)) {
(void)(ache_u_emit_mov_imm(ache_v_rcx, -9223372036854774LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(12LL, ache_v_trap_range));
}
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 8LL));
(void)(ache_u_emit_xor_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 1000000LL));
(void)(ache_u_emit_div_rr(ache_v_rcx));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 0LL));
(void)(ache_u_emit_imul_imm32(ache_v_rax, ache_v_rax, 1000LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_add_rsp(16LL));
(void)(ache_u_emit_ret());
}
void ache_u_emit_sleep_ms(__attribute__((unused)) int64_t ache_v_trap_neg, __attribute__((unused)) int64_t ache_v_trap_fail) {
int64_t ache_v_loop_top = ache_u_label_new(); (void)ache_v_loop_top;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_cmp_imm8(ache_v_rdi, 0LL));
(void)(ache_u_emit_jcc(12LL, ache_v_trap_neg));
(void)(ache_u_emit_sub_rsp(16LL));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
(void)(ache_u_emit_cqo());
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 1000LL));
(void)(ache_u_emit_idiv_rr(ache_v_rcx));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 0LL, ache_v_rax));
(void)(ache_u_emit_imul_imm32(ache_v_rdx, ache_v_rdx, 1000000LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rsp, 8LL, ache_v_rdx));
(void)(ache_u_label_define(ache_v_loop_top));
(void)(ache_u_emit_lea_mem(ache_v_rdi, ache_v_rsp, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rdi));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 35LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_done));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, -4LL));
(void)(ache_u_emit_jcc(4LL, ache_v_loop_top));
(void)(ache_u_emit_jmp(ache_v_trap_fail));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_add_rsp(16LL));
(void)(ache_u_emit_ret());
}
void ache_u_build() {
int64_t ache_v_base = 0x400000LL; (void)ache_v_base;
int64_t ache_v_header_size = 232LL; (void)ache_v_header_size;
(void)(ache_u_push_u8(0x7FLL));
(void)(ache_u_push_u8(69LL));
(void)(ache_u_push_u8(76LL));
(void)(ache_u_push_u8(70LL));
(void)(ache_u_push_u8(2LL));
(void)(ache_u_push_u8(1LL));
(void)(ache_u_push_u8(1LL));
(void)(ache_u_push_u8(0LL));
(void)(ache_u_push_zeros(8LL));
(void)(ache_u_push_u16(2LL));
(void)(ache_u_push_u16(0x3ELL));
(void)(ache_u_push_u32(1LL));
(void)(ache_u_push_u64(((int64_t)((uint64_t)(ache_v_base) + (uint64_t)(ache_v_header_size)))));
(void)(ache_u_push_u64(64LL));
(void)(ache_u_push_u64(0LL));
(void)(ache_u_push_u32(0LL));
(void)(ache_u_push_u16(64LL));
(void)(ache_u_push_u16(56LL));
(void)(ache_u_push_u16(3LL));
(void)(ache_u_push_u16(0LL));
(void)(ache_u_push_u16(0LL));
(void)(ache_u_push_u16(0LL));
(void)(ache_u_push_u32(1LL));
(void)(ache_u_push_u32(5LL));
(void)(ache_u_push_u64(0LL));
(void)(ache_u_push_u64(ache_v_base));
(void)(ache_u_push_u64(ache_v_base));
(void)(ache_u_push_u64(((int64_t)((uint64_t)(ache_v_header_size) + (uint64_t)(ache_v_rx_len)))));
(void)(ache_u_push_u64(((int64_t)((uint64_t)(ache_v_header_size) + (uint64_t)(ache_v_rx_len)))));
(void)(ache_u_push_u64(0x1000LL));
(void)(ache_u_push_u32(1LL));
(void)(ache_u_push_u32(6LL));
(void)(ache_u_push_u64(ache_v_data_page));
(void)(ache_u_push_u64(((int64_t)((uint64_t)(ache_v_base) + (uint64_t)(ache_v_data_page)))));
(void)(ache_u_push_u64(((int64_t)((uint64_t)(ache_v_base) + (uint64_t)(ache_v_data_page)))));
(void)(ache_u_push_u64(ache_v_data_len));
(void)(ache_u_push_u64(((int64_t)((uint64_t)(ache_v_data_len) + (uint64_t)(ache_v_bss_len)))));
(void)(ache_u_push_u64(0x1000LL));
(void)(ache_u_push_u32(0x6474E551LL));
(void)(ache_u_push_u32(6LL));
(void)(ache_u_push_u64(0LL));
(void)(ache_u_push_u64(0LL));
(void)(ache_u_push_u64(0LL));
(void)(ache_u_push_u64(0LL));
(void)(ache_u_push_u64(0LL));
(void)(ache_u_push_u64(0x10LL));
int64_t ache_v_i = 0LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = (ache_v_code)->len; (_a0 < _a1); })) {
(void)(ache_u_push_u8(ache_arr_get(ache_v_code, ache_v_i)));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
void ache_u_fail_native(__attribute__((unused)) const char* ache_v_msg) {
(void)(({ const char* _ache_eprint_v = ache_strcat("native subset: ", ache_v_msg); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(1LL));
}
int64_t ache_u_trap(__attribute__((unused)) const char* ache_v_msg) {
int64_t ache_v_i = 1LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = (ache_v_trap_texts)->len; (_a0 < _a1); })) {
if (({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_trap_texts, ache_v_i)); const char* _a1 = ache_v_msg; (strcmp(_a0, _a1) == 0); })) {
return ache_arr_get(ache_v_trap_labels, ache_v_i);
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
(void)(ache_arr_push(ache_v_trap_texts, (int64_t)(uintptr_t)(ache_v_msg)));
(void)(({ AcheArray* _a0 = ache_v_trap_labels; int64_t _a1 = ache_u_label_new(); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
return ache_arr_get(ache_v_trap_labels, ache_v_i);
}
int64_t ache_u_pool(__attribute__((unused)) const char* ache_v_s) {
int64_t ache_v_l = ache_u_label_new(); (void)ache_v_l;
(void)(ache_arr_push(ache_v_pool_words, (int64_t)(uintptr_t)(ache_v_s)));
(void)(ache_arr_push(ache_v_pool_ids, (int64_t)(uintptr_t)(ache_v_l)));
return ache_v_l;
}
void ache_u_emit_pool_word(__attribute__((unused)) const char* ache_v_s) {
int64_t ache_v_n = ache_str_len(ache_v_s); (void)ache_v_n;
int64_t ache_v_chunk = 256LL; (void)ache_v_chunk;
while ((((int64_t)((uint64_t)(ache_v_chunk) * (uint64_t)(ache_v_chunk))) < ache_v_n)) {
(void)((ache_v_chunk = ((int64_t)((uint64_t)(ache_v_chunk) * (uint64_t)(2LL)))));
}
int64_t ache_v_i = 0LL; (void)ache_v_i;
while ((ache_v_i < ache_v_n)) {
int64_t ache_v_end = ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(ache_v_chunk))); (void)ache_v_end;
if ((ache_v_end > ache_v_n)) {
(void)((ache_v_end = ache_v_n));
}
const char* ache_v_piece = ache_slice(ache_v_s, ache_v_i, ache_v_end); (void)ache_v_piece;
int64_t ache_v_j = 0LL; (void)ache_v_j;
while ((ache_v_j < ((int64_t)((uint64_t)(ache_v_end) - (uint64_t)(ache_v_i))))) {
(void)(ache_u_emit_u8(ache_byte_at(ache_v_piece, ache_v_j)));
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
(void)((ache_v_i = ache_v_end));
}
}
int64_t ache_u_storage() {
int64_t ache_v_d = ache_u_slot_disp(ache_v_next_slot); (void)ache_v_d;
(void)(({ int64_t _v = ache_v_next_slot; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_next_slot = _v; _v; }));
return ache_v_d;
}
int64_t ache_u_save_result() {
int64_t ache_v_d = ache_u_storage(); (void)ache_v_d;
(void)(ache_u_emit_mov_store_rbp(ache_v_d, ache_v_rax));
return ache_v_d;
}
int64_t ache_u_name_hash(__attribute__((unused)) const char* ache_v_s) {
int64_t ache_v_h = -3750763034362895579LL; (void)ache_v_h;
int64_t ache_v_n = ache_str_len(ache_v_s); (void)ache_v_n;
if ((ache_v_n > 64LL)) {
(void)((ache_v_h = ((int64_t)((uint64_t)(((int64_t)((uint64_t)(ache_v_h) ^ (uint64_t)(ache_v_n)))) * (uint64_t)(1099511628211LL)))));
const char* ache_v_head = ache_slice(ache_v_s, 0LL, 64LL); (void)ache_v_head;
const char* ache_v_tail = ache_slice(ache_v_s, ((int64_t)((uint64_t)(ache_v_n) - (uint64_t)(64LL))), ache_v_n); (void)ache_v_tail;
int64_t ache_v_i = 0LL; (void)ache_v_i;
while ((ache_v_i < 64LL)) {
(void)((ache_v_h = ((int64_t)((uint64_t)(({ int64_t _a0 = ache_v_h; int64_t _a1 = ache_byte_at(ache_v_head, ache_v_i); ((int64_t)((uint64_t)(_a0) ^ (uint64_t)(_a1))); })) * (uint64_t)(1099511628211LL)))));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
(void)((ache_v_i = 0LL));
while ((ache_v_i < 64LL)) {
(void)((ache_v_h = ((int64_t)((uint64_t)(({ int64_t _a0 = ache_v_h; int64_t _a1 = ache_byte_at(ache_v_tail, ache_v_i); ((int64_t)((uint64_t)(_a0) ^ (uint64_t)(_a1))); })) * (uint64_t)(1099511628211LL)))));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
else {
int64_t ache_v_i = 0LL; (void)ache_v_i;
while ((ache_v_i < ache_v_n)) {
(void)((ache_v_h = ((int64_t)((uint64_t)(({ int64_t _a0 = ache_v_h; int64_t _a1 = ache_byte_at(ache_v_s, ache_v_i); ((int64_t)((uint64_t)(_a0) ^ (uint64_t)(_a1))); })) * (uint64_t)(1099511628211LL)))));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
(void)((ache_v_h = ({ int64_t _a0 = ache_v_h; int64_t _a1 = ((ache_v_h >> 33LL) & 2147483647LL); ((int64_t)((uint64_t)(_a0) ^ (uint64_t)(_a1))); })));
(void)((ache_v_h = ((int64_t)((uint64_t)(ache_v_h) * (uint64_t)(-49064778989728563LL)))));
(void)((ache_v_h = ({ int64_t _a0 = ache_v_h; int64_t _a1 = ((ache_v_h >> 33LL) & 2147483647LL); ((int64_t)((uint64_t)(_a0) ^ (uint64_t)(_a1))); })));
(void)((ache_v_h = ((int64_t)((uint64_t)(ache_v_h) * (uint64_t)(-4265267296055464877LL)))));
(void)((ache_v_h = ({ int64_t _a0 = ache_v_h; int64_t _a1 = ((ache_v_h >> 33LL) & 2147483647LL); ((int64_t)((uint64_t)(_a0) ^ (uint64_t)(_a1))); })));
return ache_v_h;
}
int64_t ache_u_bucket_of(__attribute__((unused)) const char* ache_v_s, __attribute__((unused)) int64_t ache_v_cap) {
return ({ int64_t _a0 = ache_u_name_hash(ache_v_s); int64_t _a1 = ((int64_t)((uint64_t)(ache_v_cap) - (uint64_t)(1LL))); (_a0 & _a1); });
}
void ache_u_locals_truncate_native(__attribute__((unused)) int64_t ache_v_saved) {
while ((ache_v_live > ache_v_saved)) {
int64_t ache_v_j = ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_local_names, ache_v_live)); int64_t _a1 = (ache_v_local_buckets)->len; ache_u_bucket_of(_a0, _a1); }); (void)ache_v_j;
(void)(({ AcheArray* _a = ache_v_local_buckets; int64_t _i = ache_v_j; int64_t _v = (int64_t)(uintptr_t)(ache_arr_get(ache_v_local_next, ache_v_live)); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ int64_t _v = ache_v_live; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_live = _v; _v; }));
}
}
void ache_u_native_local(__attribute__((unused)) const char* ache_v_name, __attribute__((unused)) int64_t ache_v_k, __attribute__((unused)) int64_t ache_v_slot, __attribute__((unused)) int64_t ache_v_mut_flag) {
if (({ int64_t _a0 = (ache_v_local_buckets)->len; int64_t _a1 = ((int64_t)((uint64_t)(2LL) * (uint64_t)(((int64_t)((uint64_t)(ache_v_live) + (uint64_t)(1LL)))))); (_a0 < _a1); })) {
int64_t ache_v_cap = (ache_v_local_buckets)->len; (void)ache_v_cap;
if ((ache_v_cap == 0LL)) {
(void)((ache_v_cap = 64LL));
}
while ((ache_v_cap < ((int64_t)((uint64_t)(2LL) * (uint64_t)(((int64_t)((uint64_t)(ache_v_live) + (uint64_t)(1LL)))))))) {
(void)((ache_v_cap = ((int64_t)((uint64_t)(ache_v_cap) * (uint64_t)(2LL)))));
}
AcheArray* ache_v_buckets = ache_arr_of(0); (void)ache_v_buckets;
int64_t ache_v_j = 0LL; (void)ache_v_j;
while ((ache_v_j < ache_v_cap)) {
(void)(ache_arr_push(ache_v_buckets, (int64_t)(uintptr_t)(0LL)));
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
(void)((ache_v_j = 1LL));
while ((ache_v_j <= ache_v_live)) {
int64_t ache_v_b = ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_local_names, ache_v_j)); int64_t _a1 = ache_v_cap; ache_u_bucket_of(_a0, _a1); }); (void)ache_v_b;
(void)(({ AcheArray* _a = ache_v_local_next; int64_t _i = ache_v_j; int64_t _v = (int64_t)(uintptr_t)(ache_arr_get(ache_v_buckets, ache_v_b)); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_buckets; int64_t _i = ache_v_b; int64_t _v = (int64_t)(uintptr_t)(ache_v_j); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
(void)((ache_v_local_buckets = ache_v_buckets));
}
(void)(({ int64_t _v = ache_v_live; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_live = _v; _v; }));
if (({ int64_t _a0 = ache_v_live; int64_t _a1 = (ache_v_local_names)->len; (_a0 == _a1); })) {
(void)(ache_arr_push(ache_v_local_names, (int64_t)(uintptr_t)(ache_v_name)));
(void)(ache_arr_push(ache_v_local_k, (int64_t)(uintptr_t)(ache_v_k)));
(void)(ache_arr_push(ache_v_local_mut, (int64_t)(uintptr_t)(ache_v_mut_flag)));
(void)(ache_arr_push(ache_v_local_slots, (int64_t)(uintptr_t)(ache_v_slot)));
(void)(ache_arr_push(ache_v_local_next, (int64_t)(uintptr_t)(0LL)));
}
else {
(void)(({ AcheArray* _a = ache_v_local_names; int64_t _i = ache_v_live; int64_t _v = (int64_t)(uintptr_t)(ache_v_name); ache_arr_set(_a, _i, _v); (const char*)(uintptr_t)_v; }));
(void)(({ AcheArray* _a = ache_v_local_k; int64_t _i = ache_v_live; int64_t _v = (int64_t)(uintptr_t)(ache_v_k); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_local_mut; int64_t _i = ache_v_live; int64_t _v = (int64_t)(uintptr_t)(ache_v_mut_flag); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_local_slots; int64_t _i = ache_v_live; int64_t _v = (int64_t)(uintptr_t)(ache_v_slot); ache_arr_set(_a, _i, _v); _v; }));
}
int64_t ache_v_b = ({ const char* _a0 = ache_v_name; int64_t _a1 = (ache_v_local_buckets)->len; ache_u_bucket_of(_a0, _a1); }); (void)ache_v_b;
(void)(({ AcheArray* _a = ache_v_local_next; int64_t _i = ache_v_live; int64_t _v = (int64_t)(uintptr_t)(ache_arr_get(ache_v_local_buckets, ache_v_b)); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_local_buckets; int64_t _i = ache_v_b; int64_t _v = (int64_t)(uintptr_t)(ache_v_live); ache_arr_set(_a, _i, _v); _v; }));
}
int64_t ache_u_native_find(__attribute__((unused)) const char* ache_v_s) {
int64_t ache_v_i = 0LL; (void)ache_v_i;
if (((ache_v_local_buckets)->len > 0LL)) {
(void)((ache_v_i = ({ AcheArray* _a0 = ache_v_local_buckets; int64_t _a1 = ({ const char* _a0 = ache_v_s; int64_t _a1 = (ache_v_local_buckets)->len; ache_u_bucket_of(_a0, _a1); }); ache_arr_get(_a0, _a1); })));
while ((ache_v_i > 0LL)) {
if (({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_local_names, ache_v_i)); const char* _a1 = ache_v_s; (strcmp(_a0, _a1) == 0); })) {
return ache_v_i;
}
(void)((ache_v_i = ache_arr_get(ache_v_local_next, ache_v_i)));
}
}
if (((ache_v_glob_buckets)->len > 0LL)) {
(void)((ache_v_i = ({ AcheArray* _a0 = ache_v_glob_buckets; int64_t _a1 = ({ const char* _a0 = ache_v_s; int64_t _a1 = (ache_v_glob_buckets)->len; ache_u_bucket_of(_a0, _a1); }); ache_arr_get(_a0, _a1); })));
while ((ache_v_i > 0LL)) {
if (({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_globals_native, ache_v_i)); const char* _a1 = ache_v_s; (strcmp(_a0, _a1) == 0); })) {
return ((int64_t)(0 - (uint64_t)(ache_v_i)));
}
(void)((ache_v_i = ache_arr_get(ache_v_glob_next, ache_v_i)));
}
}
(void)(ache_u_fail_native(ache_strcat("unknown variable ", ache_v_s)));
return 0LL;
}
bool ache_u_is_cc_name(__attribute__((unused)) const char* ache_v_name) {
AcheArray* ache_v_names = ache_arr_of(22, (int64_t)(uintptr_t)("ache_native_cc_pool"), (int64_t)(uintptr_t)("ache_native_cc_sp"), (int64_t)(uintptr_t)("ache_native_cc_out_exp"), (int64_t)(uintptr_t)("ache_native_cc_big_alloc"), (int64_t)(uintptr_t)("ache_native_cc_big_free"), (int64_t)(uintptr_t)("ache_native_cc_big_trim"), (int64_t)(uintptr_t)("ache_native_cc_big_copy"), (int64_t)(uintptr_t)("ache_native_cc_big_set"), (int64_t)(uintptr_t)("ache_native_cc_big_mul_small"), (int64_t)(uintptr_t)("ache_native_cc_big_add_small"), (int64_t)(uintptr_t)("ache_native_cc_big_mul_pow10"), (int64_t)(uintptr_t)("ache_native_cc_big_mul_pow5"), (int64_t)(uintptr_t)("ache_native_cc_big_bitlen"), (int64_t)(uintptr_t)("ache_native_cc_big_cmp"), (int64_t)(uintptr_t)("ache_native_cc_big_sub"), (int64_t)(uintptr_t)("ache_native_cc_big_shl"), (int64_t)(uintptr_t)("ache_native_cc_big_divmod_small"), (int64_t)(uintptr_t)("ache_native_cc_big_digits"), (int64_t)(uintptr_t)("ache_native_cc_cmp_scaled"), (int64_t)(uintptr_t)("ache_native_cc_parse_core"), (int64_t)(uintptr_t)("ache_native_cc_is_space"), (int64_t)(uintptr_t)("ache_native_cc_parse_float")); (void)ache_v_names;
{ AcheArray* _a0 = ache_arr_snapshot(ache_v_names); int64_t _n0 = _a0->len;
for (int64_t _i0 = 0; _i0 < _n0; _i0++) { const char* ache_v_n = (const char*)(uintptr_t)_a0->data[_i0]; (void)ache_v_n;
if ((strcmp(ache_v_n, ache_v_name) == 0)) {
{ __auto_type _r = (true); free(_a0->data); free(_a0); return _r; }
}
} free(_a0->data); free(_a0); }
return false;
}
bool ache_u_has_rt_prefix(__attribute__((unused)) const char* ache_v_name) {
if ((ache_str_len(ache_v_name) < 15LL)) {
return false;
}
const char* ache_v_head = ache_slice(ache_v_name, 0LL, 15LL); (void)ache_v_head;
return ((strcmp(ache_v_head, "ache_native_rt_") == 0) || (strcmp(ache_v_head, "ache_native_cc_") == 0));
}
void ache_u_check_decl_name(__attribute__((unused)) const char* ache_v_name) {
if (ache_u_has_rt_prefix(ache_v_name)) {
(void)(ache_u_fail_native(ache_strcat("reserved name ", ache_v_name)));
}
}
bool ache_u_local_shadows(__attribute__((unused)) const char* ache_v_name) {
if (((ache_v_local_buckets)->len == 0LL)) {
return false;
}
int64_t ache_v_i = ({ AcheArray* _a0 = ache_v_local_buckets; int64_t _a1 = ({ const char* _a0 = ache_v_name; int64_t _a1 = (ache_v_local_buckets)->len; ache_u_bucket_of(_a0, _a1); }); ache_arr_get(_a0, _a1); }); (void)ache_v_i;
while ((ache_v_i > 0LL)) {
if (({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_local_names, ache_v_i)); const char* _a1 = ache_v_name; (strcmp(_a0, _a1) == 0); })) {
return true;
}
(void)((ache_v_i = ache_arr_get(ache_v_local_next, ache_v_i)));
}
return false;
}
void ache_u_check_mutable(__attribute__((unused)) const char* ache_v_name, __attribute__((unused)) const char* ache_v_what) {
int64_t ache_v_id = ache_u_native_find(ache_v_name); (void)ache_v_id;
if ((ache_v_id > 0LL)) {
if ((ache_arr_get(ache_v_local_mut, ache_v_id) == 0LL)) {
(void)(ache_u_fail_native(ache_concat(3, (const char*[]){ache_v_what, " immutable ", ache_v_name})));
}
}
else if ((ache_arr_get(ache_v_global_mut, ((int64_t)(0 - (uint64_t)(ache_v_id)))) == 0LL)) {
(void)(ache_u_fail_native(ache_concat(3, (const char*[]){ache_v_what, " immutable ", ache_v_name})));
}
}
int64_t ache_u_native_fn(__attribute__((unused)) const char* ache_v_s) {
if (((ache_v_fn_buckets)->len > 0LL)) {
int64_t ache_v_i = ({ AcheArray* _a0 = ache_v_fn_buckets; int64_t _a1 = ({ const char* _a0 = ache_v_s; int64_t _a1 = (ache_v_fn_buckets)->len; ache_u_bucket_of(_a0, _a1); }); ache_arr_get(_a0, _a1); }); (void)ache_v_i;
while ((ache_v_i > 0LL)) {
if (({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_functions_native, ache_v_i)); const char* _a1 = ache_v_s; (strcmp(_a0, _a1) == 0); })) {
return ache_v_i;
}
(void)((ache_v_i = ache_arr_get(ache_v_fn_next, ache_v_i)));
}
}
(void)(ache_u_fail_native(ache_strcat("unsupported function ", ache_v_s)));
return 0LL;
}
void ache_u_build_name_indexes() {
int64_t ache_v_cap = 64LL; (void)ache_v_cap;
while (({ int64_t _a0 = ache_v_cap; int64_t _a1 = ((int64_t)((uint64_t)(2LL) * (uint64_t)((ache_v_functions_native)->len))); (_a0 < _a1); })) {
(void)((ache_v_cap = ((int64_t)((uint64_t)(ache_v_cap) * (uint64_t)(2LL)))));
}
int64_t ache_v_j = 0LL; (void)ache_v_j;
while ((ache_v_j < ache_v_cap)) {
(void)(ache_arr_push(ache_v_fn_buckets, (int64_t)(uintptr_t)(0LL)));
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
while (({ int64_t _a0 = (ache_v_fn_next)->len; int64_t _a1 = (ache_v_functions_native)->len; (_a0 < _a1); })) {
(void)(ache_arr_push(ache_v_fn_next, (int64_t)(uintptr_t)(0LL)));
}
int64_t ache_v_i = ((int64_t)((uint64_t)((ache_v_functions_native)->len) - (uint64_t)(1LL))); (void)ache_v_i;
while ((ache_v_i > 0LL)) {
int64_t ache_v_b = ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_functions_native, ache_v_i)); int64_t _a1 = ache_v_cap; ache_u_bucket_of(_a0, _a1); }); (void)ache_v_b;
(void)(({ AcheArray* _a = ache_v_fn_next; int64_t _i = ache_v_i; int64_t _v = (int64_t)(uintptr_t)(ache_arr_get(ache_v_fn_buckets, ache_v_b)); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_fn_buckets; int64_t _i = ache_v_b; int64_t _v = (int64_t)(uintptr_t)(ache_v_i); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
(void)((ache_v_cap = 64LL));
while (({ int64_t _a0 = ache_v_cap; int64_t _a1 = ((int64_t)((uint64_t)(2LL) * (uint64_t)((ache_v_globals_native)->len))); (_a0 < _a1); })) {
(void)((ache_v_cap = ((int64_t)((uint64_t)(ache_v_cap) * (uint64_t)(2LL)))));
}
(void)((ache_v_j = 0LL));
while ((ache_v_j < ache_v_cap)) {
(void)(ache_arr_push(ache_v_glob_buckets, (int64_t)(uintptr_t)(0LL)));
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
while (({ int64_t _a0 = (ache_v_glob_next)->len; int64_t _a1 = (ache_v_globals_native)->len; (_a0 < _a1); })) {
(void)(ache_arr_push(ache_v_glob_next, (int64_t)(uintptr_t)(0LL)));
}
(void)((ache_v_i = 1LL));
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = (ache_v_globals_native)->len; (_a0 < _a1); })) {
int64_t ache_v_b = ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_globals_native, ache_v_i)); int64_t _a1 = ache_v_cap; ache_u_bucket_of(_a0, _a1); }); (void)ache_v_b;
(void)(({ AcheArray* _a = ache_v_glob_next; int64_t _i = ache_v_i; int64_t _v = (int64_t)(uintptr_t)(ache_arr_get(ache_v_glob_buckets, ache_v_b)); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_glob_buckets; int64_t _i = ache_v_b; int64_t _v = (int64_t)(uintptr_t)(ache_v_i); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
int64_t ache_u_parse_int_literal(__attribute__((unused)) const char* ache_v_text, __attribute__((unused)) bool ache_v_neg) {
int64_t ache_v_n = ache_str_len(ache_v_text); (void)ache_v_n;
int64_t ache_v_base = 10LL; (void)ache_v_base;
int64_t ache_v_i = 0LL; (void)ache_v_i;
if ((((ache_v_n >= 2LL) && (ache_byte_at(ache_v_text, 0LL) == 48LL)) && ((ache_byte_at(ache_v_text, 1LL) == 120LL) || (ache_byte_at(ache_v_text, 1LL) == 88LL)))) {
(void)((ache_v_i = 2LL));
(void)((ache_v_base = 16LL));
}
int64_t ache_v_chunk = 256LL; (void)ache_v_chunk;
while ((((int64_t)((uint64_t)(ache_v_chunk) * (uint64_t)(ache_v_chunk))) < ache_v_n)) {
(void)((ache_v_chunk = ((int64_t)((uint64_t)(ache_v_chunk) * (uint64_t)(2LL)))));
}
int64_t ache_v_v = 0LL; (void)ache_v_v;
while ((ache_v_i < ache_v_n)) {
int64_t ache_v_end = ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(ache_v_chunk))); (void)ache_v_end;
if ((ache_v_end > ache_v_n)) {
(void)((ache_v_end = ache_v_n));
}
const char* ache_v_piece = ache_slice(ache_v_text, ache_v_i, ache_v_end); (void)ache_v_piece;
int64_t ache_v_m = ((int64_t)((uint64_t)(ache_v_end) - (uint64_t)(ache_v_i))); (void)ache_v_m;
int64_t ache_v_j = 0LL; (void)ache_v_j;
while ((ache_v_j < ache_v_m)) {
int64_t ache_v_c = ache_byte_at(ache_v_piece, ache_v_j); (void)ache_v_c;
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
if ((ache_v_c != 95LL)) {
int64_t ache_v_d = ((int64_t)((uint64_t)(ache_v_c) - (uint64_t)(48LL))); (void)ache_v_d;
if ((ache_v_c >= 65LL)) {
(void)((ache_v_d = ((int64_t)((uint64_t)((ache_v_c | 32LL)) - (uint64_t)(87LL)))));
}
if (((ache_v_d < 0LL) || (ache_v_d >= ache_v_base))) {
(void)(ache_u_fail_native("bad integer"));
}
if ((ache_v_v < 0LL)) {
(void)(ache_u_fail_native(ache_strcat("integer literal out of range ", ache_v_text)));
}
if ((ache_v_base == 10LL)) {
int64_t ache_v_lim_digit = 7LL; (void)ache_v_lim_digit;
if (ache_v_neg) {
(void)((ache_v_lim_digit = 8LL));
}
if (((ache_v_v > 922337203685477580LL) || ((ache_v_v == 922337203685477580LL) && (ache_v_d > ache_v_lim_digit)))) {
(void)(ache_u_fail_native(ache_strcat("integer literal out of range ", ache_v_text)));
}
}
else if (((ache_v_v > 576460752303423487LL) && (!((ache_v_neg && (ache_v_v == 576460752303423488LL)) && (ache_v_d == 0LL))))) {
(void)(ache_u_fail_native(ache_strcat("integer literal out of range ", ache_v_text)));
}
(void)((ache_v_v = ((int64_t)((uint64_t)(((int64_t)((uint64_t)(ache_v_v) * (uint64_t)(ache_v_base)))) + (uint64_t)(ache_v_d)))));
}
}
(void)((ache_v_i = ache_v_end));
}
if (ache_v_neg) {
if ((ache_v_v < 0LL)) {
return ache_v_v;
}
return ((int64_t)((uint64_t)(0LL) - (uint64_t)(ache_v_v)));
}
return ache_v_v;
}
int64_t ache_u_as_int(__attribute__((unused)) const char* ache_v_s) {
return ache_u_parse_int_literal(ache_v_s, false);
}
const char* ache_u_literal_bytes(__attribute__((unused)) const char* ache_v_s) {
int64_t ache_v_n = ache_str_len(ache_v_s); (void)ache_v_n;
if ((ache_v_n <= 2LL)) {
return "";
}
if ((!ache_contains(ache_v_s, "\\"))) {
return ache_slice(ache_v_s, 1LL, ((int64_t)((uint64_t)(ache_v_n) - (uint64_t)(1LL))));
}
AcheArray* ache_v_parts = ache_split("", ","); (void)ache_v_parts;
int64_t ache_v_chunk = 256LL; (void)ache_v_chunk;
while ((((int64_t)((uint64_t)(ache_v_chunk) * (uint64_t)(ache_v_chunk))) < ache_v_n)) {
(void)((ache_v_chunk = ((int64_t)((uint64_t)(ache_v_chunk) * (uint64_t)(2LL)))));
}
int64_t ache_v_i = 1LL; (void)ache_v_i;
while ((ache_v_i < ((int64_t)((uint64_t)(ache_v_n) - (uint64_t)(1LL))))) {
int64_t ache_v_end = ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(ache_v_chunk))); (void)ache_v_end;
if ((ache_v_end > ((int64_t)((uint64_t)(ache_v_n) - (uint64_t)(1LL))))) {
(void)((ache_v_end = ((int64_t)((uint64_t)(ache_v_n) - (uint64_t)(1LL)))));
}
const char* ache_v_piece = ache_slice(ache_v_s, ache_v_i, ache_v_end); (void)ache_v_piece;
int64_t ache_v_m = ((int64_t)((uint64_t)(ache_v_end) - (uint64_t)(ache_v_i))); (void)ache_v_m;
int64_t ache_v_run = 0LL; (void)ache_v_run;
int64_t ache_v_j = 0LL; (void)ache_v_j;
int64_t ache_v_next = ache_v_end; (void)ache_v_next;
while ((ache_v_j < ache_v_m)) {
if ((ache_byte_at(ache_v_piece, ache_v_j) == 92LL)) {
if ((ache_v_run < ache_v_j)) {
(void)(({ AcheArray* _a0 = ache_v_parts; const char* _a1 = ache_slice(ache_v_piece, ache_v_run, ache_v_j); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
int64_t ache_v_c = 0LL; (void)ache_v_c;
if ((((int64_t)((uint64_t)(ache_v_j) + (uint64_t)(1LL))) < ache_v_m)) {
(void)((ache_v_c = ache_byte_at(ache_v_piece, ((int64_t)((uint64_t)(ache_v_j) + (uint64_t)(1LL))))));
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(2LL)); ache_v_j = _v; _v; }));
}
else {
(void)((ache_v_c = ache_byte_at(ache_v_s, ache_v_end)));
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
(void)((ache_v_next = ((int64_t)((uint64_t)(ache_v_end) + (uint64_t)(1LL)))));
}
if ((ache_v_c == 110LL)) {
(void)((ache_v_c = 10LL));
}
else if ((ache_v_c == 114LL)) {
(void)((ache_v_c = 13LL));
}
else if ((ache_v_c == 116LL)) {
(void)((ache_v_c = 9LL));
}
(void)(({ AcheArray* _a0 = ache_v_parts; const char* _a1 = ache_chr(ache_v_c); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)((ache_v_run = ache_v_j));
}
else {
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
}
if ((ache_v_run < ache_v_m)) {
(void)(({ AcheArray* _a0 = ache_v_parts; const char* _a1 = ache_slice(ache_v_piece, ache_v_run, ache_v_m); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
(void)((ache_v_i = ache_v_next));
}
int64_t ache_v_nparts = (ache_v_parts)->len; (void)ache_v_nparts;
while ((ache_v_nparts > 1LL)) {
int64_t ache_v_w = 0LL; (void)ache_v_w;
int64_t ache_v_r = 0LL; (void)ache_v_r;
while ((((int64_t)((uint64_t)(ache_v_r) + (uint64_t)(1LL))) < ache_v_nparts)) {
(void)(({ AcheArray* _a = ache_v_parts; int64_t _i = ache_v_w; int64_t _v = (int64_t)(uintptr_t)(({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_parts, ache_v_r)); const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_parts, ((int64_t)((uint64_t)(ache_v_r) + (uint64_t)(1LL))))); ache_strcat(_a0, _a1); })); ache_arr_set(_a, _i, _v); (const char*)(uintptr_t)_v; }));
(void)(({ int64_t _v = ache_v_w; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_w = _v; _v; }));
(void)(({ int64_t _v = ache_v_r; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(2LL)); ache_v_r = _v; _v; }));
}
if ((ache_v_r < ache_v_nparts)) {
(void)(({ AcheArray* _a = ache_v_parts; int64_t _i = ache_v_w; int64_t _v = (int64_t)(uintptr_t)(((const char*)(uintptr_t)ache_arr_get(ache_v_parts, ache_v_r))); ache_arr_set(_a, _i, _v); (const char*)(uintptr_t)_v; }));
(void)(({ int64_t _v = ache_v_w; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_w = _v; _v; }));
}
(void)((ache_v_nparts = ache_v_w));
}
if ((ache_v_nparts == 1LL)) {
return ((const char*)(uintptr_t)ache_arr_get(ache_v_parts, 0LL));
}
return "";
}
int64_t ache_u_ache_native_cc_big_alloc() {
int64_t ache_v_base = ((int64_t)((uint64_t)(ache_v_ache_native_cc_sp) * (uint64_t)(262LL))); (void)ache_v_base;
(void)(({ int64_t _v = ache_v_ache_native_cc_sp; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_ache_native_cc_sp = _v; _v; }));
while (({ int64_t _a0 = (ache_v_ache_native_cc_pool)->len; int64_t _a1 = ((int64_t)((uint64_t)(ache_v_base) + (uint64_t)(261LL))); (_a0 <= _a1); })) {
(void)(ache_arr_push(ache_v_ache_native_cc_pool, (int64_t)(uintptr_t)(0LL)));
}
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ache_v_base; int64_t _v = (int64_t)(uintptr_t)(1LL); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ((int64_t)((uint64_t)(ache_v_base) + (uint64_t)(1LL))); int64_t _v = (int64_t)(uintptr_t)(0LL); ache_arr_set(_a, _i, _v); _v; }));
return ache_v_base;
}
void ache_u_ache_native_cc_big_free() {
(void)(({ int64_t _v = ache_v_ache_native_cc_sp; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_ache_native_cc_sp = _v; _v; }));
}
void ache_u_ache_native_cc_big_trim(__attribute__((unused)) int64_t ache_v_a) {
int64_t ache_v_n = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_a); (void)ache_v_n;
while (((ache_v_n > 1LL) && (ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_n)))) == 0LL))) {
(void)(({ int64_t _v = ache_v_n; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_n = _v; _v; }));
}
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ache_v_a; int64_t _v = (int64_t)(uintptr_t)(ache_v_n); ache_arr_set(_a, _i, _v); _v; }));
}
void ache_u_ache_native_cc_big_copy(__attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src) {
int64_t ache_v_i = 0LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_src); (_a0 <= _a1); })) {
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ((int64_t)((uint64_t)(ache_v_dst) + (uint64_t)(ache_v_i))); int64_t _v = (int64_t)(uintptr_t)(ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(ache_v_src) + (uint64_t)(ache_v_i))))); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
void ache_u_ache_native_cc_big_set(__attribute__((unused)) int64_t ache_v_a, __attribute__((unused)) int64_t ache_v_v) {
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(1LL))); int64_t _v = (int64_t)(uintptr_t)((ache_v_v & 4294967295LL)); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(2LL))); int64_t _v = (int64_t)(uintptr_t)(((ache_v_v >> 32LL) & 4294967295LL)); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ache_v_a; int64_t _v = (int64_t)(uintptr_t)(2LL); ache_arr_set(_a, _i, _v); _v; }));
(void)(ache_u_ache_native_cc_big_trim(ache_v_a));
}
void ache_u_ache_native_cc_big_mul_small(__attribute__((unused)) int64_t ache_v_a, __attribute__((unused)) int64_t ache_v_m) {
int64_t ache_v_carry = 0LL; (void)ache_v_carry;
int64_t ache_v_i = 1LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_a); (_a0 <= _a1); })) {
int64_t ache_v_cur = ({ int64_t _a0 = ({ int64_t _a0 = ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i)))); int64_t _a1 = ache_v_m; ((int64_t)((uint64_t)(_a0) * (uint64_t)(_a1))); }); int64_t _a1 = ache_v_carry; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); (void)ache_v_cur;
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i))); int64_t _v = (int64_t)(uintptr_t)((ache_v_cur & 4294967295LL)); ache_arr_set(_a, _i, _v); _v; }));
(void)((ache_v_carry = (ache_v_cur >> 32LL)));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
while ((ache_v_carry > 0LL)) {
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ache_v_a; int64_t _o = ache_arr_get(_a, _i); int64_t _v = (int64_t)((uint64_t)(_o) + (uint64_t)(1LL)); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ({ int64_t _a0 = ache_v_a; int64_t _a1 = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_a); ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); int64_t _v = (int64_t)(uintptr_t)((ache_v_carry & 4294967295LL)); ache_arr_set(_a, _i, _v); _v; }));
(void)((ache_v_carry = (ache_v_carry >> 32LL)));
}
}
void ache_u_ache_native_cc_big_add_small(__attribute__((unused)) int64_t ache_v_a, __attribute__((unused)) int64_t ache_v_d) {
int64_t ache_v_carry = ache_v_d; (void)ache_v_carry;
int64_t ache_v_i = 1LL; (void)ache_v_i;
while ((ache_v_carry > 0LL)) {
if (({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_a); (_a0 > _a1); })) {
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ache_v_a; int64_t _v = (int64_t)(uintptr_t)(ache_v_i); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i))); int64_t _v = (int64_t)(uintptr_t)(0LL); ache_arr_set(_a, _i, _v); _v; }));
}
int64_t ache_v_cur = ({ int64_t _a0 = ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i)))); int64_t _a1 = ache_v_carry; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); (void)ache_v_cur;
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i))); int64_t _v = (int64_t)(uintptr_t)((ache_v_cur & 4294967295LL)); ache_arr_set(_a, _i, _v); _v; }));
(void)((ache_v_carry = (ache_v_cur >> 32LL)));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
void ache_u_ache_native_cc_big_mul_pow10(__attribute__((unused)) int64_t ache_v_a, __attribute__((unused)) int64_t ache_v_k) {
int64_t ache_v_e = ache_v_k; (void)ache_v_e;
while ((ache_v_e >= 9LL)) {
(void)(ache_u_ache_native_cc_big_mul_small(ache_v_a, 1000000000LL));
(void)(({ int64_t _v = ache_v_e; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(9LL)); ache_v_e = _v; _v; }));
}
int64_t ache_v_m = 1LL; (void)ache_v_m;
while ((ache_v_e > 0LL)) {
(void)(({ int64_t _v = ache_v_m; _v = (int64_t)((uint64_t)(_v) * (uint64_t)(10LL)); ache_v_m = _v; _v; }));
(void)(({ int64_t _v = ache_v_e; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_e = _v; _v; }));
}
if ((ache_v_m > 1LL)) {
(void)(ache_u_ache_native_cc_big_mul_small(ache_v_a, ache_v_m));
}
}
void ache_u_ache_native_cc_big_mul_pow5(__attribute__((unused)) int64_t ache_v_a, __attribute__((unused)) int64_t ache_v_k) {
int64_t ache_v_e = ache_v_k; (void)ache_v_e;
while ((ache_v_e >= 13LL)) {
(void)(ache_u_ache_native_cc_big_mul_small(ache_v_a, 1220703125LL));
(void)(({ int64_t _v = ache_v_e; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(13LL)); ache_v_e = _v; _v; }));
}
int64_t ache_v_m = 1LL; (void)ache_v_m;
while ((ache_v_e > 0LL)) {
(void)(({ int64_t _v = ache_v_m; _v = (int64_t)((uint64_t)(_v) * (uint64_t)(5LL)); ache_v_m = _v; _v; }));
(void)(({ int64_t _v = ache_v_e; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_e = _v; _v; }));
}
if ((ache_v_m > 1LL)) {
(void)(ache_u_ache_native_cc_big_mul_small(ache_v_a, ache_v_m));
}
}
int64_t ache_u_ache_native_cc_big_bitlen(__attribute__((unused)) int64_t ache_v_a) {
int64_t ache_v_top = ({ AcheArray* _a0 = ache_v_ache_native_cc_pool; int64_t _a1 = ({ int64_t _a0 = ache_v_a; int64_t _a1 = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_a); ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); }); (void)ache_v_top;
int64_t ache_v_bits = ((int64_t)((uint64_t)(((int64_t)((uint64_t)(ache_arr_get(ache_v_ache_native_cc_pool, ache_v_a)) - (uint64_t)(1LL)))) * (uint64_t)(32LL))); (void)ache_v_bits;
while ((ache_v_top > 0LL)) {
(void)(({ int64_t _v = ache_v_bits; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_bits = _v; _v; }));
(void)((ache_v_top = (ache_v_top >> 1LL)));
}
return ache_v_bits;
}
int64_t ache_u_ache_native_cc_big_cmp(__attribute__((unused)) int64_t ache_v_a, __attribute__((unused)) int64_t ache_v_b) {
if (({ int64_t _a0 = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_a); int64_t _a1 = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_b); (_a0 != _a1); })) {
if (({ int64_t _a0 = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_a); int64_t _a1 = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_b); (_a0 < _a1); })) {
return -1LL;
}
return 1LL;
}
int64_t ache_v_i = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_a); (void)ache_v_i;
while ((ache_v_i >= 1LL)) {
if (({ int64_t _a0 = ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i)))); int64_t _a1 = ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(ache_v_b) + (uint64_t)(ache_v_i)))); (_a0 != _a1); })) {
if (({ int64_t _a0 = ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i)))); int64_t _a1 = ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(ache_v_b) + (uint64_t)(ache_v_i)))); (_a0 < _a1); })) {
return -1LL;
}
return 1LL;
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
return 0LL;
}
void ache_u_ache_native_cc_big_sub(__attribute__((unused)) int64_t ache_v_a, __attribute__((unused)) int64_t ache_v_b) {
int64_t ache_v_borrow = 0LL; (void)ache_v_borrow;
int64_t ache_v_i = 1LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_a); (_a0 <= _a1); })) {
int64_t ache_v_sub = ache_v_borrow; (void)ache_v_sub;
if (({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_b); (_a0 <= _a1); })) {
(void)(({ int64_t _v = ache_v_sub; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(ache_v_b) + (uint64_t)(ache_v_i)))))); ache_v_sub = _v; _v; }));
}
int64_t ache_v_cur = ({ int64_t _a0 = ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i)))); int64_t _a1 = ache_v_sub; ((int64_t)((uint64_t)(_a0) - (uint64_t)(_a1))); }); (void)ache_v_cur;
if ((ache_v_cur < 0LL)) {
(void)(({ int64_t _v = ache_v_cur; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(4294967296LL)); ache_v_cur = _v; _v; }));
(void)((ache_v_borrow = 1LL));
}
else {
(void)((ache_v_borrow = 0LL));
}
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i))); int64_t _v = (int64_t)(uintptr_t)(ache_v_cur); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
(void)(ache_u_ache_native_cc_big_trim(ache_v_a));
}
void ache_u_ache_native_cc_big_shl(__attribute__((unused)) int64_t ache_v_a, __attribute__((unused)) int64_t ache_v_k) {
if ((ache_v_k <= 0LL)) {
return;
}
int64_t ache_v_limbs = (ache_v_k / 32LL); (void)ache_v_limbs;
int64_t ache_v_bits = (ache_v_k % 32LL); (void)ache_v_bits;
int64_t ache_v_overflow = 0LL; (void)ache_v_overflow;
if ((ache_v_bits > 0LL)) {
(void)((ache_v_overflow = ({ int64_t _a0 = ({ AcheArray* _a0 = ache_v_ache_native_cc_pool; int64_t _a1 = ({ int64_t _a0 = ache_v_a; int64_t _a1 = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_a); ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); }); int64_t _a1 = ((int64_t)((uint64_t)(32LL) - (uint64_t)(ache_v_bits))); ache_shr(_a0, _a1); })));
}
int64_t ache_v_i = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_a); (void)ache_v_i;
while ((ache_v_i >= 1LL)) {
int64_t ache_v_v = 0LL; (void)ache_v_v;
if ((ache_v_bits == 0LL)) {
(void)((ache_v_v = ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i))))));
}
else {
(void)((ache_v_v = (({ int64_t _a0 = ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i)))); int64_t _a1 = ache_v_bits; ache_shl(_a0, _a1); }) & 4294967295LL)));
if ((ache_v_i > 1LL)) {
(void)((ache_v_v = ({ int64_t _a0 = ache_v_v; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i)))) - (uint64_t)(1LL)))); int64_t _a1 = ((int64_t)((uint64_t)(32LL) - (uint64_t)(ache_v_bits))); ache_shr(_a0, _a1); }); (_a0 | _a1); })));
}
}
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ((int64_t)((uint64_t)(((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i)))) + (uint64_t)(ache_v_limbs))); int64_t _v = (int64_t)(uintptr_t)(ache_v_v); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
int64_t ache_v_j = 1LL; (void)ache_v_j;
while ((ache_v_j <= ache_v_limbs)) {
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_j))); int64_t _v = (int64_t)(uintptr_t)(0LL); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ache_v_a; int64_t _o = ache_arr_get(_a, _i); int64_t _v = (int64_t)((uint64_t)(_o) + (uint64_t)(ache_v_limbs)); ache_arr_set(_a, _i, _v); _v; }));
if ((ache_v_bits > 0LL)) {
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ache_v_a; int64_t _o = ache_arr_get(_a, _i); int64_t _v = (int64_t)((uint64_t)(_o) + (uint64_t)(1LL)); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ({ int64_t _a0 = ache_v_a; int64_t _a1 = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_a); ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); int64_t _v = (int64_t)(uintptr_t)(ache_v_overflow); ache_arr_set(_a, _i, _v); _v; }));
}
(void)(ache_u_ache_native_cc_big_trim(ache_v_a));
}
int64_t ache_u_ache_native_cc_big_divmod_small(__attribute__((unused)) int64_t ache_v_a, __attribute__((unused)) int64_t ache_v_d) {
int64_t ache_v_rem = 0LL; (void)ache_v_rem;
int64_t ache_v_i = ache_arr_get(ache_v_ache_native_cc_pool, ache_v_a); (void)ache_v_i;
while ((ache_v_i >= 1LL)) {
int64_t ache_v_cur = ({ int64_t _a0 = ((int64_t)((uint64_t)(ache_v_rem) * (uint64_t)(4294967296LL))); int64_t _a1 = ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i)))); ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); (void)ache_v_cur;
(void)(({ AcheArray* _a = ache_v_ache_native_cc_pool; int64_t _i = ((int64_t)((uint64_t)(ache_v_a) + (uint64_t)(ache_v_i))); int64_t _v = (int64_t)(uintptr_t)(ache_div(ache_v_cur, ache_v_d)); ache_arr_set(_a, _i, _v); _v; }));
(void)((ache_v_rem = ache_mod(ache_v_cur, ache_v_d)));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
(void)(ache_u_ache_native_cc_big_trim(ache_v_a));
return ache_v_rem;
}
const char* ache_u_ache_native_cc_big_digits(__attribute__((unused)) int64_t ache_v_a) {
int64_t ache_v_work = ache_u_ache_native_cc_big_alloc(); (void)ache_v_work;
(void)(ache_u_ache_native_cc_big_copy(ache_v_work, ache_v_a));
AcheArray* ache_v_parts = ache_split("", ","); (void)ache_v_parts;
while (((ache_arr_get(ache_v_ache_native_cc_pool, ache_v_work) > 1LL) || (ache_arr_get(ache_v_ache_native_cc_pool, ((int64_t)((uint64_t)(ache_v_work) + (uint64_t)(1LL)))) > 0LL))) {
int64_t ache_v_chunk = ache_u_ache_native_cc_big_divmod_small(ache_v_work, 1000000000LL); (void)ache_v_chunk;
(void)(({ AcheArray* _a0 = ache_v_parts; const char* _a1 = ache_str(ache_v_chunk); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
(void)(ache_u_ache_native_cc_big_free());
if (((ache_v_parts)->len == 0LL)) {
return "0";
}
const char* ache_v_out = ((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_parts; int64_t _a1 = ((int64_t)((uint64_t)((ache_v_parts)->len) - (uint64_t)(1LL))); ache_arr_get(_a0, _a1); })); (void)ache_v_out;
int64_t ache_v_i = ((int64_t)((uint64_t)((ache_v_parts)->len) - (uint64_t)(2LL))); (void)ache_v_i;
while ((ache_v_i >= 0LL)) {
const char* ache_v_p = ((const char*)(uintptr_t)ache_arr_get(ache_v_parts, ache_v_i)); (void)ache_v_p;
(void)(({ const char* _v = ache_v_out; _v = ache_strcat(_v, ({ const char* _a0 = ache_slice("000000000", 0LL, ((int64_t)((uint64_t)(9LL) - (uint64_t)(ache_str_len(ache_v_p))))); const char* _a1 = ache_v_p; ache_strcat(_a0, _a1); })); ache_v_out = _v; _v; }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
return ache_v_out;
}
int64_t ache_u_ache_native_cc_cmp_scaled(__attribute__((unused)) int64_t ache_v_p, __attribute__((unused)) int64_t ache_v_q, __attribute__((unused)) int64_t ache_v_e) {
int64_t ache_v_tmp = ache_u_ache_native_cc_big_alloc(); (void)ache_v_tmp;
int64_t ache_v_r = 0LL; (void)ache_v_r;
if ((ache_v_e >= 0LL)) {
(void)(ache_u_ache_native_cc_big_copy(ache_v_tmp, ache_v_q));
(void)(ache_u_ache_native_cc_big_shl(ache_v_tmp, ache_v_e));
(void)((ache_v_r = ache_u_ache_native_cc_big_cmp(ache_v_p, ache_v_tmp)));
}
else {
(void)(ache_u_ache_native_cc_big_copy(ache_v_tmp, ache_v_p));
(void)(ache_u_ache_native_cc_big_shl(ache_v_tmp, ((int64_t)(0 - (uint64_t)(ache_v_e)))));
(void)((ache_v_r = ache_u_ache_native_cc_big_cmp(ache_v_tmp, ache_v_q)));
}
(void)(ache_u_ache_native_cc_big_free());
return ache_v_r;
}
int64_t ache_u_ache_native_cc_parse_core(__attribute__((unused)) const char* ache_v_digits, __attribute__((unused)) int64_t ache_v_e10, __attribute__((unused)) bool ache_v_neg, __attribute__((unused)) bool ache_v_sticky) {
int64_t ache_v_sgn = 0LL; (void)ache_v_sgn;
if (ache_v_neg) {
(void)((ache_v_sgn = INT64_MIN));
}
int64_t ache_v_dec_exp = ({ int64_t _a0 = ache_str_len(ache_v_digits); int64_t _a1 = ache_v_e10; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); (void)ache_v_dec_exp;
if ((ache_v_dec_exp > 309LL)) {
return (ache_v_sgn | 9218868437227405312LL);
}
if ((ache_v_dec_exp < -323LL)) {
return ache_v_sgn;
}
int64_t ache_v_p = ache_u_ache_native_cc_big_alloc(); (void)ache_v_p;
int64_t ache_v_q = ache_u_ache_native_cc_big_alloc(); (void)ache_v_q;
int64_t ache_v_a = ache_u_ache_native_cc_big_alloc(); (void)ache_v_a;
int64_t ache_v_b = ache_u_ache_native_cc_big_alloc(); (void)ache_v_b;
int64_t ache_v_rem = ache_u_ache_native_cc_big_alloc(); (void)ache_v_rem;
int64_t ache_v_rem2 = ache_u_ache_native_cc_big_alloc(); (void)ache_v_rem2;
int64_t ache_v_i = 0LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_str_len(ache_v_digits); (_a0 < _a1); })) {
(void)(ache_u_ache_native_cc_big_mul_small(ache_v_p, 10LL));
(void)(({ int64_t _a0 = ache_v_p; int64_t _a1 = ((int64_t)((uint64_t)(ache_byte_at(ache_v_digits, ache_v_i)) - (uint64_t)(48LL))); ache_u_ache_native_cc_big_add_small(_a0, _a1); }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
(void)(ache_u_ache_native_cc_big_set(ache_v_q, 1LL));
if ((ache_v_e10 >= 0LL)) {
(void)(ache_u_ache_native_cc_big_mul_pow10(ache_v_p, ache_v_e10));
}
else {
(void)(ache_u_ache_native_cc_big_mul_pow10(ache_v_q, ((int64_t)(0 - (uint64_t)(ache_v_e10)))));
}
int64_t ache_v_e = ({ int64_t _a0 = ache_u_ache_native_cc_big_bitlen(ache_v_p); int64_t _a1 = ache_u_ache_native_cc_big_bitlen(ache_v_q); ((int64_t)((uint64_t)(_a0) - (uint64_t)(_a1))); }); (void)ache_v_e;
if ((ache_u_ache_native_cc_cmp_scaled(ache_v_p, ache_v_q, ache_v_e) < 0LL)) {
(void)(({ int64_t _v = ache_v_e; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_e = _v; _v; }));
}
int64_t ache_v_result = 0LL; (void)ache_v_result;
if ((ache_v_e > 1023LL)) {
(void)((ache_v_result = (ache_v_sgn | 9218868437227405312LL)));
}
else {
int64_t ache_v_shift = -1074LL; (void)ache_v_shift;
if ((ache_v_e >= -1022LL)) {
(void)((ache_v_shift = ((int64_t)((uint64_t)(ache_v_e) - (uint64_t)(52LL)))));
}
(void)(ache_u_ache_native_cc_big_copy(ache_v_a, ache_v_p));
(void)(ache_u_ache_native_cc_big_copy(ache_v_b, ache_v_q));
if ((ache_v_shift >= 0LL)) {
(void)(ache_u_ache_native_cc_big_shl(ache_v_b, ache_v_shift));
}
else {
(void)(ache_u_ache_native_cc_big_shl(ache_v_a, ((int64_t)(0 - (uint64_t)(ache_v_shift)))));
}
(void)(ache_u_ache_native_cc_big_copy(ache_v_rem, ache_v_a));
int64_t ache_v_quot = 0LL; (void)ache_v_quot;
int64_t ache_v_bit = 54LL; (void)ache_v_bit;
while ((ache_v_bit >= 0LL)) {
int64_t ache_v_tmp = ache_u_ache_native_cc_big_alloc(); (void)ache_v_tmp;
(void)(ache_u_ache_native_cc_big_copy(ache_v_tmp, ache_v_b));
(void)(ache_u_ache_native_cc_big_shl(ache_v_tmp, ache_v_bit));
if ((ache_u_ache_native_cc_big_cmp(ache_v_rem, ache_v_tmp) >= 0LL)) {
(void)(ache_u_ache_native_cc_big_sub(ache_v_rem, ache_v_tmp));
(void)((ache_v_quot = ({ int64_t _a0 = ache_v_quot; int64_t _a1 = ache_shl(1LL, ache_v_bit); (_a0 | _a1); })));
}
(void)(ache_u_ache_native_cc_big_free());
(void)(({ int64_t _v = ache_v_bit; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_bit = _v; _v; }));
}
(void)(ache_u_ache_native_cc_big_copy(ache_v_rem2, ache_v_rem));
(void)(ache_u_ache_native_cc_big_shl(ache_v_rem2, 1LL));
int64_t ache_v_c = ache_u_ache_native_cc_big_cmp(ache_v_rem2, ache_v_b); (void)ache_v_c;
if (((ache_v_c > 0LL) || ((ache_v_c == 0LL) && (ache_v_sticky || ((ache_v_quot % 2LL) == 1LL))))) {
(void)(({ int64_t _v = ache_v_quot; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_quot = _v; _v; }));
}
if ((ache_v_e >= -1022LL)) {
if ((ache_v_quot == 9007199254740992LL)) {
(void)((ache_v_quot = (ache_v_quot >> 1LL)));
(void)(({ int64_t _v = ache_v_e; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_e = _v; _v; }));
}
if ((ache_v_e > 1023LL)) {
(void)((ache_v_result = (ache_v_sgn | 9218868437227405312LL)));
}
else {
(void)((ache_v_result = ({ int64_t _a0 = ({ int64_t _a0 = ache_v_sgn; int64_t _a1 = ((int64_t)((uint64_t)(((int64_t)((uint64_t)(ache_v_e) + (uint64_t)(1023LL)))) << 52LL)); (_a0 | _a1); }); int64_t _a1 = ((int64_t)((uint64_t)(ache_v_quot) - (uint64_t)(4503599627370496LL))); (_a0 | _a1); })));
}
}
else {
(void)((ache_v_result = (ache_v_sgn | ache_v_quot)));
}
}
(void)(ache_u_ache_native_cc_big_free());
(void)(ache_u_ache_native_cc_big_free());
(void)(ache_u_ache_native_cc_big_free());
(void)(ache_u_ache_native_cc_big_free());
(void)(ache_u_ache_native_cc_big_free());
(void)(ache_u_ache_native_cc_big_free());
return ache_v_result;
}
bool ache_u_ache_native_cc_is_space(__attribute__((unused)) int64_t ache_v_c) {
return ((((ache_v_c == 32LL) || (ache_v_c == 9LL)) || (ache_v_c == 10LL)) || (ache_v_c == 13LL));
}
int64_t ache_u_ache_native_cc_parse_float(__attribute__((unused)) const char* ache_v_s) {
int64_t ache_v_nan_bits = 9221120237041090560LL; (void)ache_v_nan_bits;
int64_t ache_v_n = ache_str_len(ache_v_s); (void)ache_v_n;
int64_t ache_v_lo = 0LL; (void)ache_v_lo;
int64_t ache_v_hi = ache_v_n; (void)ache_v_hi;
while (((ache_v_lo < ache_v_hi) && ache_u_ache_native_cc_is_space(ache_byte_at(ache_v_s, ache_v_lo)))) {
(void)(({ int64_t _v = ache_v_lo; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_lo = _v; _v; }));
}
while (((ache_v_hi > ache_v_lo) && ache_u_ache_native_cc_is_space(ache_byte_at(ache_v_s, ((int64_t)((uint64_t)(ache_v_hi) - (uint64_t)(1LL))))))) {
(void)(({ int64_t _v = ache_v_hi; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_hi = _v; _v; }));
}
const char* ache_v_body = ache_slice(ache_v_s, ache_v_lo, ache_v_hi); (void)ache_v_body;
if (((strcmp(ache_v_body, "inf") == 0) || (strcmp(ache_v_body, "+inf") == 0))) {
return 9218868437227405312LL;
}
if ((strcmp(ache_v_body, "-inf") == 0)) {
return -4503599627370496LL;
}
if ((strcmp(ache_v_body, "nan") == 0)) {
return ache_v_nan_bits;
}
int64_t ache_v_i = ache_v_lo; (void)ache_v_i;
bool ache_v_neg = false; (void)ache_v_neg;
if (((ache_v_i < ache_v_hi) && ((ache_byte_at(ache_v_s, ache_v_i) == 43LL) || (ache_byte_at(ache_v_s, ache_v_i) == 45LL)))) {
(void)((ache_v_neg = (ache_byte_at(ache_v_s, ache_v_i) == 45LL)));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
const char* ache_v_digits = ""; (void)ache_v_digits;
int64_t ache_v_frac = 0LL; (void)ache_v_frac;
bool ache_v_seen_dot = false; (void)ache_v_seen_dot;
int64_t ache_v_ndig = 0LL; (void)ache_v_ndig;
int64_t ache_v_sig_total = 0LL; (void)ache_v_sig_total;
bool ache_v_sticky = false; (void)ache_v_sticky;
while ((ache_v_i < ache_v_hi)) {
int64_t ache_v_c = ache_byte_at(ache_v_s, ache_v_i); (void)ache_v_c;
if (((ache_v_c >= 48LL) && (ache_v_c <= 57LL))) {
(void)(({ int64_t _v = ache_v_ndig; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_ndig = _v; _v; }));
if (ache_v_seen_dot) {
(void)(({ int64_t _v = ache_v_frac; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_frac = _v; _v; }));
}
if (((ache_v_sig_total > 0LL) || (ache_v_c != 48LL))) {
(void)(({ int64_t _v = ache_v_sig_total; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_sig_total = _v; _v; }));
if ((ache_str_len(ache_v_digits) < 1100LL)) {
(void)(({ const char* _v = ache_v_digits; _v = ache_strcat(_v, ache_chr(ache_v_c)); ache_v_digits = _v; _v; }));
}
else if ((ache_v_c != 48LL)) {
(void)((ache_v_sticky = true));
}
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
else if (((ache_v_c == 46LL) && (!ache_v_seen_dot))) {
(void)((ache_v_seen_dot = true));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
else {
break;
}
}
if ((ache_v_ndig == 0LL)) {
return ache_v_nan_bits;
}
int64_t ache_v_exp10 = ((int64_t)(0 - (uint64_t)(ache_v_frac))); (void)ache_v_exp10;
if (((ache_v_i < ache_v_hi) && ((ache_byte_at(ache_v_s, ache_v_i) == 101LL) || (ache_byte_at(ache_v_s, ache_v_i) == 69LL)))) {
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
bool ache_v_eneg = false; (void)ache_v_eneg;
if (((ache_v_i < ache_v_hi) && ((ache_byte_at(ache_v_s, ache_v_i) == 43LL) || (ache_byte_at(ache_v_s, ache_v_i) == 45LL)))) {
(void)((ache_v_eneg = (ache_byte_at(ache_v_s, ache_v_i) == 45LL)));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
int64_t ache_v_edig = 0LL; (void)ache_v_edig;
int64_t ache_v_ev = 0LL; (void)ache_v_ev;
while ((((ache_v_i < ache_v_hi) && (ache_byte_at(ache_v_s, ache_v_i) >= 48LL)) && (ache_byte_at(ache_v_s, ache_v_i) <= 57LL))) {
if ((ache_v_ev < 100000LL)) {
(void)((ache_v_ev = ((int64_t)((uint64_t)(({ int64_t _a0 = ((int64_t)((uint64_t)(ache_v_ev) * (uint64_t)(10LL))); int64_t _a1 = ache_byte_at(ache_v_s, ache_v_i); ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); })) - (uint64_t)(48LL)))));
}
(void)(({ int64_t _v = ache_v_edig; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_edig = _v; _v; }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
if ((ache_v_edig == 0LL)) {
return ache_v_nan_bits;
}
if (ache_v_eneg) {
(void)(({ int64_t _v = ache_v_exp10; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(ache_v_ev)); ache_v_exp10 = _v; _v; }));
}
else {
(void)(({ int64_t _v = ache_v_exp10; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(ache_v_ev)); ache_v_exp10 = _v; _v; }));
}
}
if ((ache_v_i != ache_v_hi)) {
return ache_v_nan_bits;
}
if ((ache_v_sig_total == 0LL)) {
if (ache_v_neg) {
return INT64_MIN;
}
return 0LL;
}
(void)(({ int64_t _v = ache_v_exp10; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(({ int64_t _a0 = ache_v_sig_total; int64_t _a1 = ache_str_len(ache_v_digits); ((int64_t)((uint64_t)(_a0) - (uint64_t)(_a1))); }))); ache_v_exp10 = _v; _v; }));
int64_t ache_v_end = ache_str_len(ache_v_digits); (void)ache_v_end;
while (((ache_v_end > 1LL) && (ache_byte_at(ache_v_digits, ((int64_t)((uint64_t)(ache_v_end) - (uint64_t)(1LL)))) == 48LL))) {
(void)(({ int64_t _v = ache_v_end; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_end = _v; _v; }));
(void)(({ int64_t _v = ache_v_exp10; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_exp10 = _v; _v; }));
}
(void)((ache_v_digits = ache_slice(ache_v_digits, 0LL, ache_v_end)));
return ache_u_ache_native_cc_parse_core(ache_v_digits, ache_v_exp10, ache_v_neg, ache_v_sticky);
}
void ache_u_register_rt_fn(__attribute__((unused)) const char* ache_v_name, __attribute__((unused)) int64_t ache_v_ret, __attribute__((unused)) const char* ache_v_kinds) {
(void)(ache_arr_push(ache_v_functions_native, (int64_t)(uintptr_t)(ache_v_name)));
(void)(({ AcheArray* _a0 = ache_v_fn_labels; int64_t _a1 = ache_u_label_new(); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(({ AcheArray* _a0 = ache_v_fn_param_at; int64_t _a1 = (ache_v_param_kinds)->len; ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
int64_t ache_v_i = 0LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_str_len(ache_v_kinds); (_a0 < _a1); })) {
(void)(({ AcheArray* _a0 = ache_v_param_kinds; int64_t _a1 = ((int64_t)((uint64_t)(ache_byte_at(ache_v_kinds, ache_v_i)) - (uint64_t)(48LL))); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
if ((ache_v_ret == 0LL)) {
(void)(ache_arr_push(ache_v_fn_types, (int64_t)(uintptr_t)(7LL)));
}
else {
(void)(ache_arr_push(ache_v_fn_types, (int64_t)(uintptr_t)(ache_v_ret)));
}
(void)(({ AcheArray* _a0 = ache_v_fn_counts; int64_t _a1 = ache_str_len(ache_v_kinds); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
void ache_u_register_float_runtime() {
(void)(ache_arr_push(ache_v_globals_native, (int64_t)(uintptr_t)("ache_native_rt_pool")));
(void)(ache_arr_push(ache_v_global_k, (int64_t)(uintptr_t)(3LL)));
(void)(ache_arr_push(ache_v_global_mut, (int64_t)(uintptr_t)(1LL)));
(void)(ache_arr_push(ache_v_globals_native, (int64_t)(uintptr_t)("ache_native_rt_sp")));
(void)(ache_arr_push(ache_v_global_k, (int64_t)(uintptr_t)(1LL)));
(void)(ache_arr_push(ache_v_global_mut, (int64_t)(uintptr_t)(1LL)));
(void)(ache_arr_push(ache_v_globals_native, (int64_t)(uintptr_t)("ache_native_rt_out_exp")));
(void)(ache_arr_push(ache_v_global_k, (int64_t)(uintptr_t)(1LL)));
(void)(ache_arr_push(ache_v_global_mut, (int64_t)(uintptr_t)(1LL)));
(void)(ache_u_register_rt_fn("ache_native_rt_big_alloc", 1LL, ""));
(void)(ache_u_register_rt_fn("ache_native_rt_big_free", 0LL, ""));
(void)(ache_u_register_rt_fn("ache_native_rt_big_trim", 0LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_big_copy", 0LL, "11"));
(void)(ache_u_register_rt_fn("ache_native_rt_big_set", 0LL, "11"));
(void)(ache_u_register_rt_fn("ache_native_rt_big_mul_small", 0LL, "11"));
(void)(ache_u_register_rt_fn("ache_native_rt_big_add_small", 0LL, "11"));
(void)(ache_u_register_rt_fn("ache_native_rt_big_mul_pow10", 0LL, "11"));
(void)(ache_u_register_rt_fn("ache_native_rt_big_mul_pow5", 0LL, "11"));
(void)(ache_u_register_rt_fn("ache_native_rt_big_bitlen", 1LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_big_cmp", 1LL, "11"));
(void)(ache_u_register_rt_fn("ache_native_rt_big_sub", 0LL, "11"));
(void)(ache_u_register_rt_fn("ache_native_rt_big_shl", 0LL, "11"));
(void)(ache_u_register_rt_fn("ache_native_rt_big_divmod_small", 1LL, "11"));
(void)(ache_u_register_rt_fn("ache_native_rt_big_digits", 2LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_cmp_scaled", 1LL, "111"));
(void)(ache_u_register_rt_fn("ache_native_rt_parse_core", 1LL, "2166"));
(void)(ache_u_register_rt_fn("ache_native_rt_is_space", 6LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_parse_float", 1LL, "2"));
(void)(ache_u_register_rt_fn("ache_native_rt_parse_float_or", 1LL, "21"));
(void)(ache_u_register_rt_fn("ache_native_rt_exact_digits", 2LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_round_digits", 2LL, "211"));
(void)(ache_u_register_rt_fn("ache_native_rt_step_digits", 2LL, "211"));
(void)(ache_u_register_rt_fn("ache_native_rt_strip_zeros", 2LL, "2"));
(void)(ache_u_register_rt_fn("ache_native_rt_zeros", 2LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_format_short", 2LL, "216"));
(void)(ache_u_register_rt_fn("ache_native_rt_format_g", 2LL, "216"));
(void)(ache_u_register_rt_fn("ache_native_rt_str_float", 2LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_print_float", 2LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_is_nan", 6LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_is_inf", 6LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_is_finite", 6LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_abs_float", 1LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_float_cmp", 1LL, "11"));
(void)(ache_u_register_rt_fn("ache_native_rt_min_float", 1LL, "11"));
(void)(ache_u_register_rt_fn("ache_native_rt_max_float", 1LL, "11"));
(void)(ache_u_register_rt_fn("ache_native_rt_floor_float", 1LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_ceil_float", 1LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_trunc_float", 1LL, "1"));
(void)(ache_u_register_rt_fn("ache_native_rt_round_float", 1LL, "1"));
}
int64_t ache_u_find_struct(__attribute__((unused)) const char* ache_v_s) {
if (ache_map_has(ache_v_struct_idx, ache_v_s)) {
return ache_map_get(ache_v_struct_idx, ache_v_s);
}
return 0LL;
}
int64_t ache_u_find_enum(__attribute__((unused)) const char* ache_v_s) {
if (ache_map_has(ache_v_enum_idx, ache_v_s)) {
return ache_map_get(ache_v_enum_idx, ache_v_s);
}
return 0LL;
}
int64_t ache_u_native_type(__attribute__((unused)) const char* ache_v_s) {
if ((strcmp(ache_v_s, "string") == 0)) {
return 2LL;
}
if ((strcmp(ache_v_s, "bool") == 0)) {
return 6LL;
}
if ((strcmp(ache_v_s, "float") == 0)) {
return 8LL;
}
if ((strcmp(ache_v_s, "int") == 0)) {
return 1LL;
}
int64_t ache_v_sid = ache_u_find_struct(ache_v_s); (void)ache_v_sid;
if ((ache_v_sid > 0LL)) {
return ((int64_t)((uint64_t)(100LL) + (uint64_t)(ache_v_sid)));
}
int64_t ache_v_eid = ache_u_find_enum(ache_v_s); (void)ache_v_eid;
if ((ache_v_eid > 0LL)) {
return ((int64_t)((uint64_t)(100000LL) + (uint64_t)(ache_v_eid)));
}
(void)(ache_u_fail_native(ache_strcat("type ", ache_v_s)));
return 0LL;
}
int64_t ache_u_field_index(__attribute__((unused)) int64_t ache_v_sid, __attribute__((unused)) const char* ache_v_name) {
const char* ache_v_key = ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_struct_names, ache_v_sid)); const char* _a2 = ache_v_name; ache_concat(3, (const char*[]){_a0, ".", _a2}); }); (void)ache_v_key;
if (ache_map_has(ache_v_field_idx, ache_v_key)) {
return ((int64_t)((uint64_t)(ache_map_get(ache_v_field_idx, ache_v_key)) - (uint64_t)(1LL)));
}
(void)(ache_u_fail_native(({ const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_struct_names, ache_v_sid)); const char* _a3 = ache_v_name; ache_concat(4, (const char*[]){"struct ", _a1, " has no field ", _a3}); })));
return 0LL;
}
int64_t ache_u_variant_index(__attribute__((unused)) int64_t ache_v_eid, __attribute__((unused)) const char* ache_v_name) {
const char* ache_v_key = ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_enum_names, ache_v_eid)); const char* _a2 = ache_v_name; ache_concat(3, (const char*[]){_a0, ".", _a2}); }); (void)ache_v_key;
if (ache_map_has(ache_v_variant_idx, ache_v_key)) {
return ((int64_t)((uint64_t)(ache_map_get(ache_v_variant_idx, ache_v_key)) - (uint64_t)(1LL)));
}
(void)(ache_u_fail_native(({ const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_enum_names, ache_v_eid)); const char* _a3 = ache_v_name; ache_concat(4, (const char*[]){"enum ", _a1, " has no variant ", _a3}); })));
return 0LL;
}
void ache_u_emit_copy_value(__attribute__((unused)) int64_t ache_v_k) {
if ((ache_v_k < 100LL)) {
return;
}
int64_t ache_v_i = 0LL; (void)ache_v_i;
while ((ache_v_i < ache_v_copy_depth)) {
if (({ int64_t _a0 = ache_arr_get(ache_v_copy_stack, ache_v_i); int64_t _a1 = ache_v_k; (_a0 == _a1); })) {
(void)(ache_u_fail_native("recursive type copy"));
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
if (({ int64_t _a0 = ache_v_copy_depth; int64_t _a1 = (ache_v_copy_stack)->len; (_a0 == _a1); })) {
(void)(ache_arr_push(ache_v_copy_stack, (int64_t)(uintptr_t)(ache_v_k)));
}
else {
(void)(({ AcheArray* _a = ache_v_copy_stack; int64_t _i = ache_v_copy_depth; int64_t _v = (int64_t)(uintptr_t)(ache_v_k); ache_arr_set(_a, _i, _v); _v; }));
}
(void)(({ int64_t _v = ache_v_copy_depth; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_copy_depth = _v; _v; }));
int64_t ache_v_src = ache_u_save_result(); (void)ache_v_src;
if ((ache_v_k < 100000LL)) {
int64_t ache_v_sid = ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(100LL))); (void)ache_v_sid;
int64_t ache_v_words = ache_arr_get(ache_v_struct_field_count, ache_v_sid); (void)ache_v_words;
int64_t ache_v_3_bytes = ((int64_t)((uint64_t)(ache_v_words) * (uint64_t)(8LL))); (void)ache_v_3_bytes;
if ((ache_v_3_bytes == 0LL)) {
(void)((ache_v_3_bytes = 8LL));
}
(void)(ache_u_emit_mov_imm32(ache_v_rdi, ache_v_3_bytes));
(void)(ache_u_call_rt(2LL));
int64_t ache_v_dst = ache_u_save_result(); (void)ache_v_dst;
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, ache_v_src));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, ache_v_3_bytes));
(void)(ache_u_call_rt(3LL));
int64_t ache_v_j = 0LL; (void)ache_v_j;
while ((ache_v_j < ache_v_words)) {
int64_t ache_v_fk = ({ AcheArray* _a0 = ache_v_field_kinds; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_struct_field_at, ache_v_sid); int64_t _a1 = ache_v_j; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); }); (void)ache_v_fk;
if ((ache_v_fk >= 100LL)) {
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_src));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, ((int64_t)((uint64_t)(ache_v_j) * (uint64_t)(8LL)))));
(void)(ache_u_emit_copy_value(ache_v_fk));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_dst));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, ((int64_t)((uint64_t)(ache_v_j) * (uint64_t)(8LL))), ache_v_rax));
}
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_dst));
}
else {
int64_t ache_v_eid = ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(100000LL))); (void)ache_v_eid;
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 16LL));
(void)(ache_u_call_rt(2LL));
int64_t ache_v_dst = ache_u_save_result(); (void)ache_v_dst;
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, ache_v_src));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 16LL));
(void)(ache_u_call_rt(3LL));
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
int64_t ache_v_j = 0LL; (void)ache_v_j;
while (({ int64_t _a0 = ache_v_j; int64_t _a1 = ache_arr_get(ache_v_enum_var_count, ache_v_eid); (_a0 < _a1); })) {
int64_t ache_v_pk = ({ AcheArray* _a0 = ache_v_var_kinds; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_enum_var_at, ache_v_eid); int64_t _a1 = ache_v_j; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); }); (void)ache_v_pk;
if ((ache_v_pk >= 100LL)) {
int64_t ache_v_next = ache_u_label_new(); (void)ache_v_next;
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_dst));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, ache_v_j));
(void)(ache_u_emit_jcc(5LL, ache_v_next));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_src));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 8LL));
(void)(ache_u_emit_copy_value(ache_v_pk));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_dst));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 8LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_next));
}
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_dst));
}
(void)(({ int64_t _v = ache_v_copy_depth; _v = (int64_t)((uint64_t)(_v) - (uint64_t)(1LL)); ache_v_copy_depth = _v; _v; }));
}
void ache_u_emit_movq_xmm_gp(__attribute__((unused)) int64_t ache_v_xmm, __attribute__((unused)) int64_t ache_v_gp) {
(void)(ache_u_emit_u8(0x66LL));
(void)(ache_u_emit_rex(true, false, false, (ache_v_gp >= 8LL)));
(void)(ache_u_emit_u8(0x0FLL));
(void)(ache_u_emit_u8(0x6ELL));
(void)(ache_u_emit_modrm(3LL, ache_v_xmm, ache_v_gp));
}
void ache_u_emit_movq_gp_xmm(__attribute__((unused)) int64_t ache_v_gp, __attribute__((unused)) int64_t ache_v_xmm) {
(void)(ache_u_emit_u8(0x66LL));
(void)(ache_u_emit_rex(true, false, false, (ache_v_gp >= 8LL)));
(void)(ache_u_emit_u8(0x0FLL));
(void)(ache_u_emit_u8(0x7ELL));
(void)(ache_u_emit_modrm(3LL, ache_v_xmm, ache_v_gp));
}
void ache_u_emit_sse_rr(__attribute__((unused)) int64_t ache_v_op, __attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src) {
(void)(ache_u_emit_u8(0xF2LL));
(void)(ache_u_emit_u8(0x0FLL));
(void)(ache_u_emit_u8(ache_v_op));
(void)(ache_u_emit_modrm(3LL, ache_v_dst, ache_v_src));
}
void ache_u_emit_ucomisd(__attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src) {
(void)(ache_u_emit_u8(0x66LL));
(void)(ache_u_emit_u8(0x0FLL));
(void)(ache_u_emit_u8(0x2ELL));
(void)(ache_u_emit_modrm(3LL, ache_v_dst, ache_v_src));
}
void ache_u_emit_cvtsi2sd(__attribute__((unused)) int64_t ache_v_xmm, __attribute__((unused)) int64_t ache_v_gp) {
(void)(ache_u_emit_u8(0xF2LL));
(void)(ache_u_emit_rex(true, false, false, (ache_v_gp >= 8LL)));
(void)(ache_u_emit_u8(0x0FLL));
(void)(ache_u_emit_u8(0x2ALL));
(void)(ache_u_emit_modrm(3LL, ache_v_xmm, ache_v_gp));
}
void ache_u_emit_cvttsd2si(__attribute__((unused)) int64_t ache_v_gp, __attribute__((unused)) int64_t ache_v_xmm) {
(void)(ache_u_emit_u8(0xF2LL));
(void)(ache_u_emit_rex(true, (ache_v_gp >= 8LL), false, false));
(void)(ache_u_emit_u8(0x0FLL));
(void)(ache_u_emit_u8(0x2CLL));
(void)(ache_u_emit_modrm(3LL, ache_v_gp, ache_v_xmm));
}
void ache_u_load_float_operand(__attribute__((unused)) int64_t ache_v_xmm, __attribute__((unused)) int64_t ache_v_gp, __attribute__((unused)) int64_t ache_v_k) {
if ((ache_v_k == 8LL)) {
(void)(ache_u_emit_movq_xmm_gp(ache_v_xmm, ache_v_gp));
}
else {
(void)(ache_u_emit_cvtsi2sd(ache_v_xmm, ache_v_gp));
}
}
void ache_u_when_zero(__attribute__((unused)) int64_t ache_v_l) {
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_l));
}
int64_t ache_u_compare_code(__attribute__((unused)) const char* ache_v_s) {
if ((strcmp(ache_v_s, "==") == 0)) {
return 4LL;
}
if ((strcmp(ache_v_s, "!=") == 0)) {
return 5LL;
}
if ((strcmp(ache_v_s, "<") == 0)) {
return 12LL;
}
if ((strcmp(ache_v_s, ">=") == 0)) {
return 13LL;
}
if ((strcmp(ache_v_s, "<=") == 0)) {
return 14LL;
}
if ((strcmp(ache_v_s, ">") == 0)) {
return 15LL;
}
(void)(ache_u_fail_native(ache_strcat("operator ", ache_v_s)));
return 0LL;
}
void ache_u_call_rt(__attribute__((unused)) int64_t ache_v_n) {
(void)(({ AcheArray* _a = ache_v_rt_used; int64_t _i = ache_v_n; int64_t _v = (int64_t)(uintptr_t)(1LL); ache_arr_set(_a, _i, _v); _v; }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, ache_v_n)));
}
void ache_u_rt_dep(__attribute__((unused)) int64_t ache_v_n, __attribute__((unused)) int64_t ache_v_d) {
if ((ache_arr_get(ache_v_rt_used, ache_v_n) == 1LL)) {
(void)(({ AcheArray* _a = ache_v_rt_used; int64_t _i = ache_v_d; int64_t _v = (int64_t)(uintptr_t)(1LL); ache_arr_set(_a, _i, _v); _v; }));
}
}
void ache_u_close_rt() {
int64_t ache_v_pass = 0LL; (void)ache_v_pass;
while ((ache_v_pass < ache_v_rt_count)) {
(void)(ache_u_rt_dep(1LL, 5LL));
(void)(ache_u_rt_dep(2LL, 1LL));
(void)(ache_u_rt_dep(6LL, 1LL));
(void)(ache_u_rt_dep(6LL, 2LL));
(void)(ache_u_rt_dep(6LL, 3LL));
(void)(ache_u_rt_dep(6LL, 4LL));
(void)(ache_u_rt_dep(8LL, 2LL));
(void)(ache_u_rt_dep(8LL, 3LL));
(void)(ache_u_rt_dep(9LL, 1LL));
(void)(ache_u_rt_dep(9LL, 2LL));
(void)(ache_u_rt_dep(9LL, 3LL));
(void)(ache_u_rt_dep(9LL, 4LL));
(void)(ache_u_rt_dep(10LL, 1LL));
(void)(ache_u_rt_dep(10LL, 4LL));
(void)(ache_u_rt_dep(11LL, 1LL));
(void)(ache_u_rt_dep(11LL, 2LL));
(void)(ache_u_rt_dep(12LL, 1LL));
(void)(ache_u_rt_dep(13LL, 1LL));
(void)(ache_u_rt_dep(14LL, 1LL));
(void)(ache_u_rt_dep(15LL, 1LL));
(void)(ache_u_rt_dep(17LL, 26LL));
(void)(ache_u_rt_dep(18LL, 2LL));
(void)(ache_u_rt_dep(19LL, 1LL));
(void)(ache_u_rt_dep(19LL, 2LL));
(void)(ache_u_rt_dep(19LL, 3LL));
(void)(ache_u_rt_dep(20LL, 4LL));
(void)(ache_u_rt_dep(20LL, 5LL));
(void)(ache_u_rt_dep(20LL, 8LL));
(void)(ache_u_rt_dep(127LL, 20LL));
(void)(ache_u_rt_dep(21LL, 2LL));
(void)(ache_u_rt_dep(21LL, 3LL));
(void)(ache_u_rt_dep(21LL, 4LL));
(void)(ache_u_rt_dep(21LL, 5LL));
(void)(ache_u_rt_dep(21LL, 7LL));
(void)(ache_u_rt_dep(22LL, 2LL));
(void)(ache_u_rt_dep(22LL, 5LL));
(void)(ache_u_rt_dep(22LL, 7LL));
(void)(ache_u_rt_dep(24LL, 1LL));
(void)(ache_u_rt_dep(24LL, 4LL));
(void)(ache_u_rt_dep(24LL, 5LL));
(void)(ache_u_rt_dep(25LL, 2LL));
(void)(ache_u_rt_dep(25LL, 3LL));
(void)(ache_u_rt_dep(25LL, 4LL));
(void)(ache_u_rt_dep(25LL, 5LL));
(void)(ache_u_rt_dep(26LL, 2LL));
(void)(ache_u_rt_dep(26LL, 4LL));
(void)(ache_u_rt_dep(28LL, 2LL));
(void)(ache_u_rt_dep(29LL, 1LL));
(void)(ache_u_rt_dep(29LL, 2LL));
(void)(ache_u_rt_dep(29LL, 7LL));
(void)(ache_u_rt_dep(29LL, 27LL));
(void)(ache_u_rt_dep(30LL, 4LL));
(void)(ache_u_rt_dep(30LL, 5LL));
(void)(ache_u_rt_dep(30LL, 7LL));
(void)(ache_u_rt_dep(30LL, 27LL));
(void)(ache_u_rt_dep(31LL, 7LL));
(void)(ache_u_rt_dep(31LL, 27LL));
(void)(ache_u_rt_dep(32LL, 7LL));
(void)(ache_u_rt_dep(32LL, 18LL));
(void)(ache_u_rt_dep(32LL, 19LL));
(void)(ache_u_rt_dep(33LL, 2LL));
(void)(ache_u_rt_dep(33LL, 4LL));
(void)(ache_u_rt_dep(34LL, 2LL));
(void)(ache_u_rt_dep(34LL, 3LL));
(void)(ache_u_rt_dep(34LL, 4LL));
(void)(ache_u_rt_dep(34LL, 5LL));
(void)(ache_u_rt_dep(35LL, 2LL));
(void)(ache_u_rt_dep(35LL, 3LL));
(void)(ache_u_rt_dep(42LL, 43LL));
(void)(ache_u_rt_dep(42LL, 44LL));
(void)(ache_u_rt_dep(43LL, 5LL));
(void)(ache_u_rt_dep(44LL, 5LL));
(void)(ache_u_rt_dep(45LL, 4LL));
(void)(ache_u_rt_dep(45LL, 51LL));
(void)(ache_u_rt_dep(46LL, 4LL));
(void)(ache_u_rt_dep(46LL, 51LL));
(void)(ache_u_rt_dep(49LL, 2LL));
(void)(ache_u_rt_dep(49LL, 4LL));
(void)(ache_u_rt_dep(50LL, 2LL));
(void)(ache_u_rt_dep(50LL, 4LL));
(void)(ache_u_rt_dep(52LL, 2LL));
(void)(ache_u_rt_dep(52LL, 4LL));
(void)(ache_u_rt_dep(53LL, 4LL));
(void)(ache_u_rt_dep(53LL, 26LL));
(void)(ache_u_rt_dep(53LL, 54LL));
(void)(ache_u_rt_dep(54LL, 5LL));
(void)(ache_u_rt_dep(55LL, 2LL));
(void)(ache_u_rt_dep(55LL, 4LL));
(void)(ache_u_rt_dep(56LL, 2LL));
(void)(ache_u_rt_dep(56LL, 3LL));
(void)(ache_u_rt_dep(56LL, 4LL));
(void)(ache_u_rt_dep(56LL, 57LL));
(void)(ache_u_rt_dep(57LL, 5LL));
(void)(ache_u_rt_dep(58LL, 2LL));
(void)(ache_u_rt_dep(58LL, 3LL));
(void)(ache_u_rt_dep(58LL, 4LL));
(void)(ache_u_rt_dep(59LL, 2LL));
(void)(ache_u_rt_dep(59LL, 3LL));
(void)(ache_u_rt_dep(59LL, 4LL));
(void)(ache_u_rt_dep(62LL, 2LL));
(void)(ache_u_rt_dep(62LL, 3LL));
(void)(ache_u_rt_dep(62LL, 4LL));
(void)(ache_u_rt_dep(62LL, 63LL));
(void)(ache_u_rt_dep(62LL, 64LL));
(void)(ache_u_rt_dep(63LL, 5LL));
(void)(ache_u_rt_dep(64LL, 5LL));
(void)(ache_u_rt_dep(65LL, 2LL));
(void)(ache_u_rt_dep(65LL, 3LL));
(void)(ache_u_rt_dep(65LL, 4LL));
(void)(ache_u_rt_dep(65LL, 66LL));
(void)(ache_u_rt_dep(65LL, 67LL));
(void)(ache_u_rt_dep(66LL, 5LL));
(void)(ache_u_rt_dep(67LL, 5LL));
(void)(ache_u_rt_dep(68LL, 2LL));
(void)(ache_u_rt_dep(68LL, 3LL));
(void)(ache_u_rt_dep(68LL, 4LL));
(void)(ache_u_rt_dep(68LL, 69LL));
(void)(ache_u_rt_dep(69LL, 5LL));
(void)(ache_u_rt_dep(70LL, 9LL));
(void)(ache_u_rt_dep(70LL, 18LL));
(void)(ache_u_rt_dep(70LL, 19LL));
(void)(ache_u_rt_dep(72LL, 1LL));
(void)(ache_u_rt_dep(72LL, 2LL));
(void)(ache_u_rt_dep(72LL, 3LL));
(void)(ache_u_rt_dep(72LL, 4LL));
(void)(ache_u_rt_dep(73LL, 4LL));
(void)(ache_u_rt_dep(73LL, 9LL));
(void)(ache_u_rt_dep(74LL, 4LL));
(void)(ache_u_rt_dep(74LL, 9LL));
(void)(ache_u_rt_dep(75LL, 4LL));
(void)(ache_u_rt_dep(75LL, 9LL));
(void)(ache_u_rt_dep(76LL, 4LL));
(void)(ache_u_rt_dep(76LL, 9LL));
(void)(ache_u_rt_dep(78LL, 79LL));
(void)(ache_u_rt_dep(78LL, 80LL));
(void)(ache_u_rt_dep(79LL, 5LL));
(void)(ache_u_rt_dep(80LL, 5LL));
(void)(ache_u_rt_dep(81LL, 82LL));
(void)(ache_u_rt_dep(81LL, 83LL));
(void)(ache_u_rt_dep(82LL, 5LL));
(void)(ache_u_rt_dep(83LL, 5LL));
(void)(ache_u_rt_dep(84LL, 85LL));
(void)(ache_u_rt_dep(85LL, 5LL));
(void)(ache_u_rt_dep(86LL, 92LL));
(void)(ache_u_rt_dep(87LL, 3LL));
(void)(ache_u_rt_dep(87LL, 93LL));
(void)(ache_u_rt_dep(88LL, 1LL));
(void)(ache_u_rt_dep(88LL, 2LL));
(void)(ache_u_rt_dep(88LL, 3LL));
(void)(ache_u_rt_dep(88LL, 93LL));
(void)(ache_u_rt_dep(90LL, 94LL));
(void)(ache_u_rt_dep(91LL, 93LL));
(void)(ache_u_rt_dep(92LL, 5LL));
(void)(ache_u_rt_dep(93LL, 95LL));
(void)(ache_u_rt_dep(94LL, 95LL));
(void)(ache_u_rt_dep(95LL, 4LL));
(void)(ache_u_rt_dep(95LL, 5LL));
(void)(ache_u_rt_dep(95LL, 8LL));
(void)(ache_u_rt_dep(97LL, 7LL));
(void)(ache_u_rt_dep(102LL, 106LL));
(void)(ache_u_rt_dep(103LL, 106LL));
(void)(ache_u_rt_dep(104LL, 107LL));
(void)(ache_u_rt_dep(105LL, 107LL));
(void)(ache_u_rt_dep(107LL, 4LL));
(void)(ache_u_rt_dep(107LL, 5LL));
(void)(ache_u_rt_dep(107LL, 7LL));
(void)(ache_u_rt_dep(110LL, 2LL));
(void)(ache_u_rt_dep(110LL, 3LL));
(void)(ache_u_rt_dep(110LL, 7LL));
(void)(ache_u_rt_dep(110LL, 18LL));
(void)(ache_u_rt_dep(110LL, 19LL));
(void)(ache_u_rt_dep(110LL, 116LL));
(void)(ache_u_rt_dep(113LL, 4LL));
(void)(ache_u_rt_dep(113LL, 18LL));
(void)(ache_u_rt_dep(113LL, 19LL));
(void)(ache_u_rt_dep(114LL, 2LL));
(void)(ache_u_rt_dep(114LL, 115LL));
(void)(ache_u_rt_dep(115LL, 5LL));
(void)(ache_u_rt_dep(116LL, 4LL));
(void)(ache_u_rt_dep(116LL, 5LL));
(void)(ache_u_rt_dep(120LL, 121LL));
(void)(ache_u_rt_dep(121LL, 1LL));
(void)(ache_u_rt_dep(121LL, 2LL));
(void)(ache_u_rt_dep(121LL, 3LL));
(void)(ache_u_rt_dep(121LL, 122LL));
(void)(ache_u_rt_dep(121LL, 123LL));
(void)(ache_u_rt_dep(121LL, 124LL));
(void)(ache_u_rt_dep(121LL, 125LL));
(void)(ache_u_rt_dep(122LL, 5LL));
(void)(ache_u_rt_dep(123LL, 5LL));
(void)(ache_u_rt_dep(124LL, 5LL));
(void)(ache_u_rt_dep(125LL, 5LL));
(void)(ache_u_rt_dep(126LL, 7LL));
(void)(ache_u_rt_dep(128LL, 7LL));
(void)(ache_u_rt_dep(128LL, 27LL));
(void)(ache_u_rt_dep(130LL, 2LL));
(void)(ache_u_rt_dep(130LL, 3LL));
(void)(ache_u_rt_dep(130LL, 4LL));
(void)(ache_u_rt_dep(131LL, 2LL));
(void)(ache_u_rt_dep(131LL, 7LL));
(void)(ache_u_rt_dep(132LL, 2LL));
(void)(ache_u_rt_dep(132LL, 3LL));
(void)(ache_u_rt_dep(132LL, 4LL));
(void)(ache_u_rt_dep(133LL, 2LL));
(void)(ache_u_rt_dep(133LL, 3LL));
(void)(ache_u_rt_dep(133LL, 4LL));
(void)(ache_u_rt_dep(134LL, 4LL));
(void)(ache_u_rt_dep(134LL, 9LL));
(void)(ache_u_rt_dep(134LL, 51LL));
(void)(ache_u_rt_dep(135LL, 4LL));
(void)(ache_u_rt_dep(135LL, 9LL));
(void)(ache_u_rt_dep(135LL, 51LL));
(void)(ache_u_rt_dep(136LL, 4LL));
(void)(ache_u_rt_dep(136LL, 9LL));
(void)(ache_u_rt_dep(136LL, 18LL));
(void)(ache_u_rt_dep(136LL, 19LL));
(void)(ache_u_rt_dep(136LL, 26LL));
(void)(ache_u_rt_dep(137LL, 4LL));
(void)(ache_u_rt_dep(137LL, 9LL));
(void)(ache_u_rt_dep(137LL, 18LL));
(void)(ache_u_rt_dep(137LL, 19LL));
(void)(ache_u_rt_dep(137LL, 52LL));
(void)(ache_u_rt_dep(138LL, 4LL));
(void)(ache_u_rt_dep(138LL, 9LL));
(void)(ache_u_rt_dep(138LL, 18LL));
(void)(ache_u_rt_dep(138LL, 19LL));
(void)(ache_u_rt_dep(139LL, 18LL));
(void)(ache_u_rt_dep(139LL, 19LL));
(void)(ache_u_rt_dep(139LL, 30LL));
(void)(ache_u_rt_dep(139LL, 32LL));
(void)(ache_u_rt_dep(142LL, 2LL));
(void)(ache_u_rt_dep(142LL, 3LL));
(void)(ache_u_rt_dep(143LL, 2LL));
(void)(ache_u_rt_dep(143LL, 3LL));
(void)(ache_u_rt_dep(143LL, 4LL));
(void)(ache_u_rt_dep(143LL, 18LL));
(void)(ache_u_rt_dep(143LL, 19LL));
(void)(ache_u_rt_dep(143LL, 26LL));
(void)(ache_u_rt_dep(144LL, 2LL));
(void)(ache_u_rt_dep(144LL, 3LL));
(void)(ache_u_rt_dep(144LL, 4LL));
(void)(ache_u_rt_dep(144LL, 18LL));
(void)(ache_u_rt_dep(144LL, 19LL));
(void)(ache_u_rt_dep(144LL, 26LL));
(void)(ache_u_rt_dep(145LL, 2LL));
(void)(ache_u_rt_dep(145LL, 3LL));
(void)(ache_u_rt_dep(145LL, 4LL));
(void)(ache_u_rt_dep(145LL, 18LL));
(void)(ache_u_rt_dep(145LL, 19LL));
(void)(ache_u_rt_dep(145LL, 26LL));
(void)(ache_u_rt_dep(146LL, 2LL));
(void)(ache_u_rt_dep(140LL, 5LL));
(void)(ache_u_rt_dep(140LL, 7LL));
(void)(ache_u_rt_dep(140LL, 18LL));
(void)(ache_u_rt_dep(140LL, 19LL));
(void)(ache_u_rt_dep(149LL, 7LL));
(void)(ache_u_rt_dep(149LL, 27LL));
(void)(ache_u_rt_dep(150LL, 2LL));
(void)(ache_u_rt_dep(150LL, 3LL));
(void)(ache_u_rt_dep(150LL, 4LL));
(void)(({ int64_t _v = ache_v_pass; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_pass = _v; _v; }));
}
}
int64_t ache_u_combine(__attribute__((unused)) const char* ache_v_s, __attribute__((unused)) int64_t ache_v_lk, __attribute__((unused)) int64_t ache_v_rk) {
if (((ache_v_lk >= 100000LL) || (ache_v_rk >= 100000LL))) {
if ((ache_v_lk != ache_v_rk)) {
(void)(ache_u_fail_native("operand type mismatch"));
}
if (((strcmp(ache_v_s, "==") != 0) && (strcmp(ache_v_s, "!=") != 0))) {
(void)(ache_u_fail_native(ache_concat(3, (const char*[]){"operator ", ache_v_s, " on enum"})));
}
int64_t ache_v_eid = ((int64_t)((uint64_t)(ache_v_lk) - (uint64_t)(100000LL))); (void)ache_v_eid;
int64_t ache_v_lslot = ache_u_storage(); (void)ache_v_lslot;
(void)(ache_u_emit_mov_store_rbp(ache_v_lslot, ache_v_rdi));
int64_t ache_v_rslot = ache_u_storage(); (void)ache_v_rslot;
(void)(ache_u_emit_mov_store_rbp(ache_v_rslot, ache_v_rsi));
int64_t ache_v_equal = ache_u_label_new(); (void)ache_v_equal;
int64_t ache_v_unequal = ache_u_label_new(); (void)ache_v_unequal;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_lslot));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_rslot));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(5LL, ache_v_unequal));
int64_t ache_v_tag = 0LL; (void)ache_v_tag;
while (({ int64_t _a0 = ache_v_tag; int64_t _a1 = ache_arr_get(ache_v_enum_var_count, ache_v_eid); (_a0 < _a1); })) {
int64_t ache_v_vk = ({ AcheArray* _a0 = ache_v_var_kinds; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_enum_var_at, ache_v_eid); int64_t _a1 = ache_v_tag; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); }); (void)ache_v_vk;
if ((ache_v_vk != 0LL)) {
int64_t ache_v_next = ache_u_label_new(); (void)ache_v_next;
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_lslot));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rcx, 0LL));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, ache_v_tag));
(void)(ache_u_emit_jcc(5LL, ache_v_next));
if ((ache_v_vk == 2LL)) {
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_lslot));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rcx, 8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_rslot));
(void)(ache_u_emit_mov_load_mem(ache_v_rsi, ache_v_rcx, 8LL));
(void)(ache_u_call_rt(7LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_equal));
}
else if ((ache_v_vk == 8LL)) {
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_lslot));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rcx, 8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_rslot));
(void)(ache_u_emit_mov_load_mem(ache_v_rsi, ache_v_rcx, 8LL));
(void)(ache_u_load_float_operand(0LL, ache_v_rdi, 8LL));
(void)(ache_u_load_float_operand(1LL, ache_v_rsi, 8LL));
(void)(ache_u_emit_ucomisd(0LL, 1LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
(void)(ache_u_emit_setcc(11LL, ache_v_rcx));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_equal));
}
else {
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_lslot));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rcx, 8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_rslot));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 8LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_equal));
}
(void)(ache_u_emit_jmp(ache_v_unequal));
(void)(ache_u_label_define(ache_v_next));
}
(void)(({ int64_t _v = ache_v_tag; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_tag = _v; _v; }));
}
(void)(ache_u_label_define(ache_v_equal));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_unequal));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_label_define(ache_v_done));
if ((strcmp(ache_v_s, "!=") == 0)) {
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
}
return 6LL;
}
if (((ache_v_lk == 8LL) || (ache_v_rk == 8LL))) {
if ((((ache_v_lk != 8LL) && (ache_v_lk != 1LL)) || ((ache_v_rk != 8LL) && (ache_v_rk != 1LL)))) {
(void)(ache_u_fail_native(ache_strcat("operand types for ", ache_v_s)));
}
if ((((strcmp(ache_v_s, "==") == 0) || (strcmp(ache_v_s, "!=") == 0)) && (ache_v_lk != ache_v_rk))) {
(void)(ache_u_fail_native(ache_strcat("operand types for ", ache_v_s)));
}
(void)(ache_u_load_float_operand(0LL, ache_v_rdi, ache_v_lk));
(void)(ache_u_load_float_operand(1LL, ache_v_rsi, ache_v_rk));
if ((strcmp(ache_v_s, "+") == 0)) {
(void)(ache_u_emit_sse_rr(0x58LL, 0LL, 1LL));
}
else if ((strcmp(ache_v_s, "-") == 0)) {
(void)(ache_u_emit_sse_rr(0x5CLL, 0LL, 1LL));
}
else if ((strcmp(ache_v_s, "*") == 0)) {
(void)(ache_u_emit_sse_rr(0x59LL, 0LL, 1LL));
}
else if ((strcmp(ache_v_s, "/") == 0)) {
(void)(ache_u_emit_sse_rr(0x5ELL, 0LL, 1LL));
}
else if (((((((strcmp(ache_v_s, "==") == 0) || (strcmp(ache_v_s, "!=") == 0)) || (strcmp(ache_v_s, "<") == 0)) || (strcmp(ache_v_s, "<=") == 0)) || (strcmp(ache_v_s, ">") == 0)) || (strcmp(ache_v_s, ">=") == 0))) {
(void)(ache_u_emit_ucomisd(0LL, 1LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 0LL));
if ((strcmp(ache_v_s, "==") == 0)) {
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
(void)(ache_u_emit_setcc(11LL, ache_v_rcx));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
}
else if ((strcmp(ache_v_s, "!=") == 0)) {
(void)(ache_u_emit_setcc(5LL, ache_v_rax));
(void)(ache_u_emit_setcc(10LL, ache_v_rcx));
(void)(ache_u_emit_or_rr(ache_v_rax, ache_v_rcx));
}
else if ((strcmp(ache_v_s, "<") == 0)) {
(void)(ache_u_emit_setcc(2LL, ache_v_rax));
(void)(ache_u_emit_setcc(11LL, ache_v_rcx));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
}
else if ((strcmp(ache_v_s, "<=") == 0)) {
(void)(ache_u_emit_setcc(6LL, ache_v_rax));
(void)(ache_u_emit_setcc(11LL, ache_v_rcx));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
}
else if ((strcmp(ache_v_s, ">") == 0)) {
(void)(ache_u_emit_setcc(7LL, ache_v_rax));
}
else {
(void)(ache_u_emit_setcc(3LL, ache_v_rax));
}
return 6LL;
}
else {
(void)(ache_u_fail_native(ache_concat(3, (const char*[]){"operator ", ache_v_s, " on float"})));
}
(void)(ache_u_emit_movq_gp_xmm(ache_v_rax, 0LL));
return 8LL;
}
if ((ache_v_lk != ache_v_rk)) {
(void)(ache_u_fail_native("operand type mismatch"));
}
int64_t ache_v_k = ache_v_lk; (void)ache_v_k;
if ((((ache_v_k != 1LL) && (ache_v_k != 2LL)) && (ache_v_k != 6LL))) {
(void)(ache_u_fail_native("operator on non-scalar"));
}
if ((((ache_v_k == 6LL) && (strcmp(ache_v_s, "==") != 0)) && (strcmp(ache_v_s, "!=") != 0))) {
(void)(ache_u_fail_native(ache_concat(3, (const char*[]){"operator ", ache_v_s, " on bool"})));
}
if (((strcmp(ache_v_s, "+") == 0) && (ache_v_k == 2LL))) {
(void)(ache_u_call_rt(6LL));
return 2LL;
}
if ((((((((ache_v_k == 2LL) && (strcmp(ache_v_s, "==") != 0)) && (strcmp(ache_v_s, "!=") != 0)) && (strcmp(ache_v_s, "<") != 0)) && (strcmp(ache_v_s, ">=") != 0)) && (strcmp(ache_v_s, "<=") != 0)) && (strcmp(ache_v_s, ">") != 0))) {
(void)(ache_u_fail_native(ache_concat(3, (const char*[]){"operator ", ache_v_s, " on string"})));
}
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
if ((strcmp(ache_v_s, "+") == 0)) {
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rsi));
}
else if ((strcmp(ache_v_s, "-") == 0)) {
(void)(ache_u_emit_sub_rr(ache_v_rax, ache_v_rsi));
}
else if ((strcmp(ache_v_s, "*") == 0)) {
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_rsi));
}
else if ((strcmp(ache_v_s, "/") == 0)) {
(void)(ache_u_call_rt(12LL));
}
else if ((strcmp(ache_v_s, "%") == 0)) {
(void)(ache_u_call_rt(13LL));
}
else if ((strcmp(ache_v_s, "<<") == 0)) {
(void)(ache_u_call_rt(14LL));
}
else if ((strcmp(ache_v_s, ">>") == 0)) {
(void)(ache_u_call_rt(15LL));
}
else if ((strcmp(ache_v_s, "&") == 0)) {
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rsi));
}
else if ((strcmp(ache_v_s, "|") == 0)) {
(void)(ache_u_emit_or_rr(ache_v_rax, ache_v_rsi));
}
else if ((strcmp(ache_v_s, "^") == 0)) {
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rsi));
}
else {
if ((ache_v_k == 2LL)) {
(void)(ache_u_call_rt(7LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
}
else {
(void)(ache_u_emit_cmp_rr(ache_v_rdi, ache_v_rsi));
}
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(({ int64_t _a0 = ache_u_compare_code(ache_v_s); int64_t _a1 = ache_v_rax; ache_u_emit_setcc(_a0, _a1); }));
return 6LL;
}
return 1LL;
}
int64_t ache_u_array_address(__attribute__((unused)) int64_t ache_v_i) {
int64_t ache_v_a = ache_arr_get(ache_v_nchild, ache_v_i); (void)ache_v_a;
int64_t ache_v_k = ache_u_expr_native(ache_v_a); (void)ache_v_k;
if (((ache_v_k != 3LL) && (ache_v_k != 4LL))) {
(void)(ache_u_fail_native("index on non-array"));
}
int64_t ache_v_slot = ache_u_save_result(); (void)ache_v_slot;
if ((ache_u_expr_native(ache_arr_get(ache_v_nnext, ache_v_a)) != 1LL)) {
(void)(ache_u_fail_native("index type"));
}
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_slot));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_call_rt(20LL));
return ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(2LL)));
}
int64_t ache_u_field_chain_kind(__attribute__((unused)) int64_t ache_v_a) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "ident") == 0)) {
int64_t ache_v_id = ache_u_native_find(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a))); (void)ache_v_id;
if ((ache_v_id > 0LL)) {
return ache_arr_get(ache_v_local_k, ache_v_id);
}
return ache_arr_get(ache_v_global_k, ((int64_t)(0 - (uint64_t)(ache_v_id))));
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "field") != 0)) {
(void)(ache_u_fail_native("assignment target"));
}
int64_t ache_v_base = ache_u_field_chain_kind(ache_arr_get(ache_v_nchild, ache_v_a)); (void)ache_v_base;
if (((ache_v_base < 100LL) || (ache_v_base >= 100000LL))) {
(void)(ache_u_fail_native(ache_strcat("field of non-struct ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a)))));
}
int64_t ache_v_sid = ((int64_t)((uint64_t)(ache_v_base) - (uint64_t)(100LL))); (void)ache_v_sid;
return ({ AcheArray* _a0 = ache_v_field_kinds; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_struct_field_at, ache_v_sid); int64_t _a1 = ({ int64_t _a0 = ache_v_sid; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a)); ache_u_field_index(_a0, _a1); }); ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); });
}
int64_t ache_u_field_offset(__attribute__((unused)) int64_t ache_v_a) {
int64_t ache_v_base = ache_u_field_chain_kind(ache_arr_get(ache_v_nchild, ache_v_a)); (void)ache_v_base;
return ((int64_t)((uint64_t)(({ int64_t _a0 = ((int64_t)((uint64_t)(ache_v_base) - (uint64_t)(100LL))); const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a)); ache_u_field_index(_a0, _a1); })) * (uint64_t)(8LL)));
}
void ache_u_emit_chain_value(__attribute__((unused)) int64_t ache_v_a) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "ident") == 0)) {
int64_t ache_v_id = ache_u_native_find(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a))); (void)ache_v_id;
if ((ache_v_id > 0LL)) {
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_local_slots, ache_v_id); ache_u_emit_mov_load_rbp(_a0, _a1); }));
}
else {
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = ((int64_t)((uint64_t)(64LL) - (uint64_t)(((int64_t)((uint64_t)(8LL) * (uint64_t)(ache_v_id)))))); ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
}
return;
}
(void)(ache_u_emit_chain_value(ache_arr_get(ache_v_nchild, ache_v_a)));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_v_rax; int64_t _a2 = ache_u_field_offset(ache_v_a); ache_u_emit_mov_load_mem(_a0, _a1, _a2); }));
}
void ache_u_emit_field_address(__attribute__((unused)) int64_t ache_v_a) {
(void)(ache_u_emit_chain_value(ache_arr_get(ache_v_nchild, ache_v_a)));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_v_rax; int64_t _a2 = ache_u_field_offset(ache_v_a); ache_u_emit_lea_mem(_a0, _a1, _a2); }));
}
int64_t ache_u_bin_native(__attribute__((unused)) int64_t ache_v_i) {
int64_t ache_v_a = ache_arr_get(ache_v_nchild, ache_v_i); (void)ache_v_a;
int64_t ache_v_b = ache_arr_get(ache_v_nnext, ache_v_a); (void)ache_v_b;
const char* ache_v_op = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); (void)ache_v_op;
if ((((((((((((strcmp(ache_v_op, "=") == 0) || (strcmp(ache_v_op, "+=") == 0)) || (strcmp(ache_v_op, "-=") == 0)) || (strcmp(ache_v_op, "*=") == 0)) || (strcmp(ache_v_op, "/=") == 0)) || (strcmp(ache_v_op, "%=") == 0)) || (strcmp(ache_v_op, "&=") == 0)) || (strcmp(ache_v_op, "|=") == 0)) || (strcmp(ache_v_op, "^=") == 0)) || (strcmp(ache_v_op, "<<=") == 0)) || (strcmp(ache_v_op, ">>=") == 0))) {
int64_t ache_v_k = 1LL; (void)ache_v_k;
int64_t ache_v_dest = 0LL; (void)ache_v_dest;
int64_t ache_v_arr = 0LL; (void)ache_v_arr;
int64_t ache_v_idx = 0LL; (void)ache_v_idx;
int64_t ache_v_old = 0LL; (void)ache_v_old;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "index") == 0)) {
int64_t ache_v_base = ache_arr_get(ache_v_nchild, ache_v_a); (void)ache_v_base;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "ident") != 0)) {
(void)(ache_u_fail_native("assignment target"));
}
int64_t ache_v_t = ache_u_expr_native(ache_v_base); (void)ache_v_t;
if (((ache_v_t != 3LL) && (ache_v_t != 4LL))) {
(void)(ache_u_fail_native("index on non-array"));
}
(void)((ache_v_k = ((int64_t)((uint64_t)(ache_v_t) - (uint64_t)(2LL)))));
(void)((ache_v_arr = ache_u_save_result()));
if ((ache_u_expr_native(ache_arr_get(ache_v_nnext, ache_v_base)) != 1LL)) {
(void)(ache_u_fail_native("index type"));
}
(void)((ache_v_idx = ache_u_save_result()));
if ((strcmp(ache_v_op, "=") != 0)) {
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_arr));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, ache_v_idx));
(void)(ache_u_call_rt(20LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)((ache_v_old = ache_u_save_result()));
}
}
else if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "field") == 0)) {
int64_t ache_v_root = ache_v_a; (void)ache_v_root;
while ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_root)), "field") == 0)) {
(void)((ache_v_root = ache_arr_get(ache_v_nchild, ache_v_root)));
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_root)), "ident") != 0)) {
(void)(ache_u_fail_native("assignment target"));
}
(void)(ache_u_check_mutable(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_root)), "assignment through"));
(void)((ache_v_k = ache_u_field_chain_kind(ache_v_a)));
if ((strcmp(ache_v_op, "=") != 0)) {
(void)(ache_u_emit_field_address(ache_v_a));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)((ache_v_old = ache_u_save_result()));
}
}
else if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "ident") == 0)) {
(void)(ache_u_check_mutable(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a)), "assignment to"));
if ((strcmp(ache_v_op, "=") == 0)) {
(void)(ache_u_native_check_assign_alias(ache_v_b, " "));
}
if (((strcmp(ache_v_op, "=") == 0) && ache_u_native_aliases_immutable(ache_v_b, " "))) {
(void)(ache_u_fail_native(ache_concat(3, (const char*[]){"cannot assign a mutable alias of an " "immutable value to '", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a)), "'"})));
}
int64_t ache_v_v = ache_u_native_find(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a))); (void)ache_v_v;
if ((ache_v_v > 0LL)) {
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_local_slots, ache_v_v); ache_u_emit_lea_rbp(_a0, _a1); }));
(void)((ache_v_k = ache_arr_get(ache_v_local_k, ache_v_v)));
}
else {
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = ((int64_t)((uint64_t)(64LL) - (uint64_t)(((int64_t)((uint64_t)(8LL) * (uint64_t)(ache_v_v)))))); ache_u_emit_lea_rip_add(_a0, _a1, _a2); }));
(void)((ache_v_k = ache_arr_get(ache_v_global_k, ((int64_t)(0 - (uint64_t)(ache_v_v))))));
}
(void)((ache_v_dest = ache_u_save_result()));
if ((strcmp(ache_v_op, "=") != 0)) {
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)((ache_v_old = ache_u_save_result()));
}
}
else {
(void)(ache_u_fail_native("assignment target"));
}
if (((((strcmp(ache_v_op, "=") != 0) && (ache_v_k != 1LL)) && (ache_v_k != 2LL)) && (ache_v_k != 8LL))) {
(void)(ache_u_fail_native("compound assignment type"));
}
int64_t ache_v_rhs_k = ache_u_expr_native(ache_v_b); (void)ache_v_rhs_k;
if ((ache_v_rhs_k != ache_v_k)) {
if (((((strcmp(ache_v_op, "=") != 0) && (strcmp(ache_v_op, "%=") != 0)) && (ache_v_k == 8LL)) && (ache_v_rhs_k == 1LL))) {
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_cvtsi2sd(0LL, ache_v_rdi));
(void)(ache_u_emit_movq_gp_xmm(ache_v_rax, 0LL));
}
else {
(void)(ache_u_fail_native("assignment type"));
}
}
if ((strcmp(ache_v_op, "=") != 0)) {
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_old));
if ((strcmp(ache_v_op, "<<=") == 0)) {
(void)(ache_u_combine("<<", ache_v_k, ache_v_k));
}
else if ((strcmp(ache_v_op, ">>=") == 0)) {
(void)(ache_u_combine(">>", ache_v_k, ache_v_k));
}
else {
(void)(({ const char* _a0 = ache_slice(ache_v_op, 0LL, 1LL); int64_t _a1 = ache_v_k; int64_t _a2 = ache_v_k; ache_u_combine(_a0, _a1, _a2); }));
}
}
else {
(void)(ache_u_emit_copy_value(ache_v_k));
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "field") == 0)) {
int64_t ache_v_val = ache_u_save_result(); (void)ache_v_val;
(void)(ache_u_emit_field_address(ache_v_a));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_val));
(void)(ache_u_emit_mov_store_mem(ache_v_rax, 0LL, ache_v_rcx));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rcx));
}
else if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "index") == 0)) {
int64_t ache_v_val = ache_u_save_result(); (void)ache_v_val;
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_arr));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, ache_v_idx));
(void)(ache_u_call_rt(127LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_val));
(void)(ache_u_emit_mov_store_mem(ache_v_rax, 0LL, ache_v_rcx));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rcx));
}
else {
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_dest));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 0LL, ache_v_rax));
}
return ache_v_k;
}
int64_t ache_v_left = ache_u_expr_native(ache_v_a); (void)ache_v_left;
if (((strcmp(ache_v_op, "&&") == 0) || (strcmp(ache_v_op, "||") == 0))) {
if ((ache_v_left != 6LL)) {
(void)(ache_u_fail_native("logical operand type"));
}
int64_t ache_v_end = ache_u_label_new(); (void)ache_v_end;
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
if ((strcmp(ache_v_op, "&&") == 0)) {
(void)(ache_u_emit_jcc(4LL, ache_v_end));
}
else {
(void)(ache_u_emit_jcc(5LL, ache_v_end));
}
if ((ache_u_expr_native(ache_v_b) != 6LL)) {
(void)(ache_u_fail_native("logical operand type"));
}
(void)(ache_u_label_define(ache_v_end));
return 6LL;
}
if (((ache_v_left >= 100000LL) && ((strcmp(ache_v_op, "==") == 0) || (strcmp(ache_v_op, "!=") == 0)))) {
(void)(ache_u_emit_copy_value(ache_v_left));
}
int64_t ache_v_slot = ache_u_save_result(); (void)ache_v_slot;
int64_t ache_v_right = ache_u_expr_native(ache_v_b); (void)ache_v_right;
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_slot));
return ache_u_combine(ache_v_op, ache_v_left, ache_v_right);
}
bool ache_u_native_aliases_immutable(__attribute__((unused)) int64_t ache_v_idx, __attribute__((unused)) const char* ache_v_shadow) {
const char* ache_v_kind = ((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_idx)); (void)ache_v_kind;
if ((strcmp(ache_v_kind, "ident") == 0)) {
if (({ const char* _a0 = ache_v_shadow; const char* _a1 = ache_concat(3, (const char*[]){" ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)), " "}); ache_contains(_a0, _a1); })) {
return false;
}
int64_t ache_v_id = ache_u_native_find(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx))); (void)ache_v_id;
if ((ache_v_id > 0LL)) {
return ((((ache_arr_get(ache_v_local_k, ache_v_id) == 3LL) || (ache_arr_get(ache_v_local_k, ache_v_id) == 4LL)) || (ache_arr_get(ache_v_local_k, ache_v_id) == 5LL)) && (ache_arr_get(ache_v_local_mut, ache_v_id) == 0LL));
}
return ((((ache_arr_get(ache_v_global_k, ((int64_t)(0 - (uint64_t)(ache_v_id)))) == 3LL) || (ache_arr_get(ache_v_global_k, ((int64_t)(0 - (uint64_t)(ache_v_id)))) == 4LL)) || (ache_arr_get(ache_v_global_k, ((int64_t)(0 - (uint64_t)(ache_v_id)))) == 5LL)) && (ache_arr_get(ache_v_global_mut, ((int64_t)(0 - (uint64_t)(ache_v_id)))) == 0LL));
}
if ((strcmp(ache_v_kind, "match") == 0)) {
int64_t ache_v_arm = ({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_idx); ache_arr_get(_a0, _a1); }); (void)ache_v_arm;
while ((ache_v_arm >= 0LL)) {
int64_t ache_v_pat = ache_arr_get(ache_v_nchild, ache_v_arm); (void)ache_v_pat;
const char* ache_v_sh = ache_v_shadow; (void)ache_v_sh;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "call") == 0)) {
int64_t ache_v_bind = ({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_pat); ache_arr_get(_a0, _a1); }); (void)ache_v_bind;
if ((((ache_v_bind >= 0LL) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_bind)), "ident") == 0)) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind)), "_") != 0))) {
(void)((ache_v_sh = ({ const char* _a0 = ache_v_shadow; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind)); ache_concat(3, (const char*[]){_a0, _a1, " "}); })));
}
}
if (({ int64_t _a0 = ache_arr_get(ache_v_nnext, ache_v_pat); const char* _a1 = ache_v_sh; ache_u_native_aliases_immutable(_a0, _a1); })) {
return true;
}
(void)((ache_v_arm = ache_arr_get(ache_v_nnext, ache_v_arm)));
}
return false;
}
if (((strcmp(ache_v_kind, "bin") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)), "=") == 0))) {
return ({ int64_t _a0 = ({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_idx); ache_arr_get(_a0, _a1); }); const char* _a1 = ache_v_shadow; ache_u_native_aliases_immutable(_a0, _a1); });
}
return false;
}
void ache_u_native_check_assign_alias(__attribute__((unused)) int64_t ache_v_idx, __attribute__((unused)) const char* ache_v_shadow) {
const char* ache_v_kind = ((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_idx)); (void)ache_v_kind;
if ((strcmp(ache_v_kind, "match") == 0)) {
(void)(({ int64_t _a0 = ache_arr_get(ache_v_nchild, ache_v_idx); const char* _a1 = ache_v_shadow; ache_u_native_check_assign_alias(_a0, _a1); }));
int64_t ache_v_arm = ({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_idx); ache_arr_get(_a0, _a1); }); (void)ache_v_arm;
while ((ache_v_arm >= 0LL)) {
int64_t ache_v_pat = ache_arr_get(ache_v_nchild, ache_v_arm); (void)ache_v_pat;
const char* ache_v_sh = ache_v_shadow; (void)ache_v_sh;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "call") == 0)) {
int64_t ache_v_bind = ({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_pat); ache_arr_get(_a0, _a1); }); (void)ache_v_bind;
if ((((ache_v_bind >= 0LL) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_bind)), "ident") == 0)) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind)), "_") != 0))) {
(void)((ache_v_sh = ({ const char* _a0 = ache_v_shadow; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind)); ache_concat(3, (const char*[]){_a0, _a1, " "}); })));
}
}
(void)(({ int64_t _a0 = ache_arr_get(ache_v_nnext, ache_v_pat); const char* _a1 = ache_v_sh; ache_u_native_check_assign_alias(_a0, _a1); }));
(void)((ache_v_arm = ache_arr_get(ache_v_nnext, ache_v_arm)));
}
}
else if (((strcmp(ache_v_kind, "bin") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_idx)), "=") == 0))) {
int64_t ache_v_a = ache_arr_get(ache_v_nchild, ache_v_idx); (void)ache_v_a;
int64_t ache_v_b = ache_arr_get(ache_v_nnext, ache_v_a); (void)ache_v_b;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "ident") == 0)) {
if (({ const char* _a0 = ache_v_shadow; const char* _a1 = ache_concat(3, (const char*[]){" ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a)), " "}); ache_contains(_a0, _a1); })) {
(void)(ache_u_fail_native(ache_strcat("assignment to immutable ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a)))));
}
(void)(ache_u_check_mutable(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a)), "assignment to"));
(void)(ache_u_native_check_assign_alias(ache_v_b, ache_v_shadow));
if (ache_u_native_aliases_immutable(ache_v_b, ache_v_shadow)) {
(void)(ache_u_fail_native(ache_concat(3, (const char*[]){"cannot assign a mutable alias of an " "immutable value to '", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a)), "'"})));
}
}
else {
(void)(ache_u_native_check_assign_alias(ache_v_b, ache_v_shadow));
}
}
}
int64_t ache_u_native_arity(__attribute__((unused)) const char* ache_v_name) {
if (((((((((strcmp(ache_v_name, "arg_count") == 0) || (strcmp(ache_v_name, "map_new") == 0)) || (strcmp(ache_v_name, "now_ms") == 0)) || (strcmp(ache_v_name, "monotonic_ms") == 0)) || (strcmp(ache_v_name, "read_line") == 0)) || (strcmp(ache_v_name, "read_stdin") == 0)) || (strcmp(ache_v_name, "cwd") == 0)) || (strcmp(ache_v_name, "pid") == 0))) {
return 0LL;
}
if (((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((((strcmp(ache_v_name, "len") == 0) || (strcmp(ache_v_name, "str") == 0)) || (strcmp(ache_v_name, "chr") == 0)) || (strcmp(ache_v_name, "is_digit") == 0)) || (strcmp(ache_v_name, "is_hex_digit") == 0)) || (strcmp(ache_v_name, "arg") == 0)) || (strcmp(ache_v_name, "read_file") == 0)) || (strcmp(ache_v_name, "make_executable") == 0)) || (strcmp(ache_v_name, "exit") == 0)) || (strcmp(ache_v_name, "print") == 0)) || (strcmp(ache_v_name, "file_exists") == 0)) || (strcmp(ache_v_name, "is_dir") == 0)) || (strcmp(ache_v_name, "is_file") == 0)) || (strcmp(ache_v_name, "file_size") == 0)) || (strcmp(ache_v_name, "eprint") == 0)) || (strcmp(ache_v_name, "lower") == 0)) || (strcmp(ache_v_name, "parse_float") == 0)) || (strcmp(ache_v_name, "str_float") == 0)) || (strcmp(ache_v_name, "is_nan") == 0)) || (strcmp(ache_v_name, "is_inf") == 0)) || (strcmp(ache_v_name, "is_finite") == 0)) || (strcmp(ache_v_name, "floor") == 0)) || (strcmp(ache_v_name, "ceil") == 0)) || (strcmp(ache_v_name, "sqrt") == 0)) || (strcmp(ache_v_name, "abs") == 0)) || (strcmp(ache_v_name, "copy") == 0)) || (strcmp(ache_v_name, "remove_file") == 0)) || (strcmp(ache_v_name, "file_readable") == 0)) || (strcmp(ache_v_name, "pop") == 0)) || (strcmp(ache_v_name, "clear") == 0)) || (strcmp(ache_v_name, "parse_int") == 0)) || (strcmp(ache_v_name, "is_alpha") == 0)) || (strcmp(ache_v_name, "is_space") == 0)) || (strcmp(ache_v_name, "upper") == 0)) || (strcmp(ache_v_name, "trim") == 0)) || (strcmp(ache_v_name, "fields") == 0)) || (strcmp(ache_v_name, "path_dir") == 0)) || (strcmp(ache_v_name, "path_base") == 0)) || (strcmp(ache_v_name, "path_ext") == 0)) || (strcmp(ache_v_name, "path_stem") == 0)) || (strcmp(ache_v_name, "sleep_ms") == 0)) || (strcmp(ache_v_name, "sort") == 0)) || (strcmp(ache_v_name, "sort_strings") == 0)) || (strcmp(ache_v_name, "reverse") == 0)) || (strcmp(ache_v_name, "env_get") == 0)) || (strcmp(ache_v_name, "env_has") == 0)) || (strcmp(ache_v_name, "env_unset") == 0)) || (strcmp(ache_v_name, "chdir") == 0)) || (strcmp(ache_v_name, "list_dir") == 0)) || (strcmp(ache_v_name, "mkdir") == 0)) || (strcmp(ache_v_name, "to_bytes") == 0)) || (strcmp(ache_v_name, "from_bytes") == 0)) || (strcmp(ache_v_name, "map_len") == 0)) || (strcmp(ache_v_name, "map_keys") == 0)) || (strcmp(ache_v_name, "is_lower") == 0)) || (strcmp(ache_v_name, "is_upper") == 0)) || (strcmp(ache_v_name, "mkdir_all") == 0)) || (strcmp(ache_v_name, "to_int") == 0)) || (strcmp(ache_v_name, "to_float") == 0)) || (strcmp(ache_v_name, "trim_start") == 0)) || (strcmp(ache_v_name, "trim_end") == 0)) || (strcmp(ache_v_name, "lines") == 0)) || (strcmp(ache_v_name, "map_values") == 0)) || (strcmp(ache_v_name, "read_bytes") == 0)) || (strcmp(ache_v_name, "remove_dir") == 0)) || (strcmp(ache_v_name, "round") == 0)) || (strcmp(ache_v_name, "trunc") == 0)) || (strcmp(ache_v_name, "capitalize") == 0)) || (strcmp(ache_v_name, "is_alnum") == 0)) || (strcmp(ache_v_name, "signum") == 0))) {
return 1LL;
}
if ((((((((((((((((((((((((((((((((((((strcmp(ache_v_name, "push") == 0) || (strcmp(ache_v_name, "byte_at") == 0)) || (strcmp(ache_v_name, "contains") == 0)) || (strcmp(ache_v_name, "index_of") == 0)) || (strcmp(ache_v_name, "write_bytes") == 0)) || (strcmp(ache_v_name, "split") == 0)) || (strcmp(ache_v_name, "join") == 0)) || (strcmp(ache_v_name, "map_get") == 0)) || (strcmp(ache_v_name, "min") == 0)) || (strcmp(ache_v_name, "max") == 0)) || (strcmp(ache_v_name, "rename_file") == 0)) || (strcmp(ache_v_name, "remove_at") == 0)) || (strcmp(ache_v_name, "truncate") == 0)) || (strcmp(ache_v_name, "starts_with") == 0)) || (strcmp(ache_v_name, "ends_with") == 0)) || (strcmp(ache_v_name, "last_index_of") == 0)) || (strcmp(ache_v_name, "count") == 0)) || (strcmp(ache_v_name, "repeat") == 0)) || (strcmp(ache_v_name, "trim_chars") == 0)) || (strcmp(ache_v_name, "path_join") == 0)) || (strcmp(ache_v_name, "write_file") == 0)) || (strcmp(ache_v_name, "append_file") == 0)) || (strcmp(ache_v_name, "map_has") == 0)) || (strcmp(ache_v_name, "gcd") == 0)) || (strcmp(ache_v_name, "lcm") == 0)) || (strcmp(ache_v_name, "copy_file") == 0)) || (strcmp(ache_v_name, "parse_int_or") == 0)) || (strcmp(ache_v_name, "parse_float_or") == 0)) || (strcmp(ache_v_name, "strip_prefix") == 0)) || (strcmp(ache_v_name, "strip_suffix") == 0)) || (strcmp(ache_v_name, "split_once") == 0)) || (strcmp(ache_v_name, "rsplit_once") == 0)) || (strcmp(ache_v_name, "env_set") == 0)) || (strcmp(ache_v_name, "map_remove") == 0)) || (strcmp(ache_v_name, "pow_int") == 0))) {
return 2LL;
}
if (((((((((((strcmp(ache_v_name, "slice") == 0) || (strcmp(ache_v_name, "replace") == 0)) || (strcmp(ache_v_name, "insert") == 0)) || (strcmp(ache_v_name, "swap") == 0)) || (strcmp(ache_v_name, "pad_left") == 0)) || (strcmp(ache_v_name, "pad_right") == 0)) || (strcmp(ache_v_name, "index_of_from") == 0)) || (strcmp(ache_v_name, "map_set") == 0)) || (strcmp(ache_v_name, "map_get_or") == 0)) || (strcmp(ache_v_name, "clamp") == 0))) {
return 3LL;
}
return -1LL;
}
void ache_u_check_arity(__attribute__((unused)) const char* ache_v_name, __attribute__((unused)) int64_t ache_v_nargs, __attribute__((unused)) int64_t ache_v_want) {
if ((ache_v_nargs != ache_v_want)) {
(void)(ache_u_fail_native(ache_strcat("arity ", ache_v_name)));
}
}
void ache_u_check_stmt_call(__attribute__((unused)) const char* ache_v_name, __attribute__((unused)) int64_t ache_v_stmt_pos) {
if ((ache_v_stmt_pos == 0LL)) {
(void)(ache_u_fail_native(ache_strcat(ache_v_name, " returns void")));
}
}
void ache_u_check_target(__attribute__((unused)) const char* ache_v_name, __attribute__((unused)) int64_t ache_v_f) {
int64_t ache_v_a = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_a;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "ident") != 0)) {
(void)(ache_u_fail_native(ache_strcat(ache_v_name, " target")));
}
(void)(({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a)); const char* _a1 = ache_strcat(ache_v_name, " on"); ache_u_check_mutable(_a0, _a1); }));
}
bool ache_u_name_is_var(__attribute__((unused)) const char* ache_v_name) {
if (ache_u_local_shadows(ache_v_name)) {
return true;
}
if (((ache_v_glob_buckets)->len > 0LL)) {
int64_t ache_v_i = ({ AcheArray* _a0 = ache_v_glob_buckets; int64_t _a1 = ({ const char* _a0 = ache_v_name; int64_t _a1 = (ache_v_glob_buckets)->len; ache_u_bucket_of(_a0, _a1); }); ache_arr_get(_a0, _a1); }); (void)ache_v_i;
while ((ache_v_i > 0LL)) {
if (({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_globals_native, ache_v_i)); const char* _a1 = ache_v_name; (strcmp(_a0, _a1) == 0); })) {
return true;
}
(void)((ache_v_i = ache_arr_get(ache_v_glob_next, ache_v_i)));
}
}
return false;
}
int64_t ache_u_construct_enum(__attribute__((unused)) int64_t ache_v_eid, __attribute__((unused)) int64_t ache_v_vidx, __attribute__((unused)) int64_t ache_v_arg_slot) {
int64_t ache_v_pk = ({ AcheArray* _a0 = ache_v_var_kinds; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_enum_var_at, ache_v_eid); int64_t _a1 = ache_v_vidx; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); }); (void)ache_v_pk;
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 16LL));
(void)(ache_u_call_rt(2LL));
int64_t ache_v_dst = ache_u_save_result(); (void)ache_v_dst;
(void)(ache_u_emit_mov_imm32(ache_v_rcx, ache_v_vidx));
(void)(ache_u_emit_mov_store_mem(ache_v_rax, 0LL, ache_v_rcx));
if ((ache_v_pk == 0LL)) {
(void)(ache_u_emit_xor_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_dst));
(void)(ache_u_emit_mov_store_mem(ache_v_rax, 8LL, ache_v_rcx));
}
else {
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_arg_slot));
(void)(ache_u_emit_copy_value(ache_v_pk));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_dst));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 8LL, ache_v_rax));
}
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_dst));
return ((int64_t)((uint64_t)(100000LL) + (uint64_t)(ache_v_eid)));
}
int64_t ache_u_enum_ctor_native(__attribute__((unused)) int64_t ache_v_i) {
int64_t ache_v_f = ache_arr_get(ache_v_nchild, ache_v_i); (void)ache_v_f;
int64_t ache_v_base = ache_arr_get(ache_v_nchild, ache_v_f); (void)ache_v_base;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "ident") != 0)) {
(void)(ache_u_fail_native("indirect call"));
}
int64_t ache_v_eid = ache_u_find_enum(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base))); (void)ache_v_eid;
if ((ache_v_eid == 0LL)) {
(void)(ache_u_fail_native("indirect call"));
}
int64_t ache_v_vidx = ({ int64_t _a0 = ache_v_eid; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)); ache_u_variant_index(_a0, _a1); }); (void)ache_v_vidx;
int64_t ache_v_pk = ({ AcheArray* _a0 = ache_v_var_kinds; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_enum_var_at, ache_v_eid); int64_t _a1 = ache_v_vidx; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); }); (void)ache_v_pk;
int64_t ache_v_parg = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_parg;
if ((ache_v_pk == 0LL)) {
if ((ache_v_parg >= 0LL)) {
(void)(ache_u_fail_native(ache_strcat("variant takes no payload ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)))));
}
return ache_u_construct_enum(ache_v_eid, ache_v_vidx, -1LL);
}
if (((ache_v_parg < 0LL) || (ache_arr_get(ache_v_nnext, ache_v_parg) >= 0LL))) {
(void)(ache_u_fail_native(ache_strcat("variant payload arity ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)))));
}
if (({ int64_t _a0 = ache_u_expr_native(ache_v_parg); int64_t _a1 = ache_v_pk; (_a0 != _a1); })) {
(void)(ache_u_fail_native("variant payload type"));
}
return ({ int64_t _a0 = ache_v_eid; int64_t _a1 = ache_v_vidx; int64_t _a2 = ache_u_save_result(); ache_u_construct_enum(_a0, _a1, _a2); });
}
int64_t ache_u_struct_ctor_native(__attribute__((unused)) int64_t ache_v_i, __attribute__((unused)) int64_t ache_v_sid) {
int64_t ache_v_words = ache_arr_get(ache_v_struct_field_count, ache_v_sid); (void)ache_v_words;
AcheArray* ache_v_slots = ache_arr_of(1, (int64_t)(uintptr_t)(0LL)); (void)ache_v_slots;
int64_t ache_v_p = ({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_i); ache_arr_get(_a0, _a1); }); (void)ache_v_p;
int64_t ache_v_j = 0LL; (void)ache_v_j;
while ((ache_v_p >= 0LL)) {
if ((ache_v_j >= ache_v_words)) {
(void)(ache_u_fail_native(ache_strcat("field count ", ((const char*)(uintptr_t)ache_arr_get(ache_v_struct_names, ache_v_sid)))));
}
int64_t ache_v_fk = ({ AcheArray* _a0 = ache_v_field_kinds; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_struct_field_at, ache_v_sid); int64_t _a1 = ache_v_j; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); }); (void)ache_v_fk;
if (({ int64_t _a0 = ache_u_expr_native(ache_v_p); int64_t _a1 = ache_v_fk; (_a0 != _a1); })) {
(void)(ache_u_fail_native(ache_strcat("field type in construction of ", ((const char*)(uintptr_t)ache_arr_get(ache_v_struct_names, ache_v_sid)))));
}
(void)(ache_u_emit_copy_value(ache_v_fk));
(void)(({ AcheArray* _a0 = ache_v_slots; int64_t _a1 = ache_u_save_result(); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
if ((ache_v_j != ache_v_words)) {
(void)(ache_u_fail_native(ache_strcat("field count ", ((const char*)(uintptr_t)ache_arr_get(ache_v_struct_names, ache_v_sid)))));
}
int64_t ache_v_4_bytes = ((int64_t)((uint64_t)(ache_v_words) * (uint64_t)(8LL))); (void)ache_v_4_bytes;
if ((ache_v_4_bytes == 0LL)) {
(void)((ache_v_4_bytes = 8LL));
}
(void)(ache_u_emit_mov_imm32(ache_v_rdi, ache_v_4_bytes));
(void)(ache_u_call_rt(2LL));
int64_t ache_v_dst = ache_u_save_result(); (void)ache_v_dst;
(void)((ache_v_j = 0LL));
while ((ache_v_j < ache_v_words)) {
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_slots, ((int64_t)((uint64_t)(ache_v_j) + (uint64_t)(1LL)))); ache_u_emit_mov_load_rbp(_a0, _a1); }));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_dst));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, ((int64_t)((uint64_t)(ache_v_j) * (uint64_t)(8LL))), ache_v_rax));
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_dst));
return ((int64_t)((uint64_t)(100LL) + (uint64_t)(ache_v_sid)));
}
void ache_u_emit_abs_u(__attribute__((unused)) int64_t ache_v_dst, __attribute__((unused)) int64_t ache_v_src) {
(void)(ache_u_emit_mov_rr(ache_v_dst, ache_v_src));
(void)(ache_u_emit_test_rr(ache_v_dst, ache_v_dst));
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_jcc(13LL, ache_v_done));
(void)(ache_u_emit_neg_rr(ache_v_dst));
(void)(ache_u_label_define(ache_v_done));
}
void ache_u_emit_gcd_loop() {
int64_t ache_v_top = ache_u_label_new(); (void)ache_v_top;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_label_define(ache_v_top));
(void)(ache_u_emit_test_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_done));
(void)(ache_u_emit_mov_rr(ache_v_r8, ache_v_rcx));
(void)(ache_u_emit_xor_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_div_rr(ache_v_rcx));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r8));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rdx));
(void)(ache_u_emit_jmp(ache_v_top));
(void)(ache_u_label_define(ache_v_done));
}
int64_t ache_u_call_native(__attribute__((unused)) int64_t ache_v_i, __attribute__((unused)) int64_t ache_v_stmt_pos) {
int64_t ache_v_f = ache_arr_get(ache_v_nchild, ache_v_i); (void)ache_v_f;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_f)), "field") == 0)) {
return ache_u_enum_ctor_native(ache_v_i);
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_f)), "ident") != 0)) {
(void)(ache_u_fail_native("indirect call"));
}
const char* ache_v_name = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)); (void)ache_v_name;
int64_t ache_v_sid = ache_u_find_struct(ache_v_name); (void)ache_v_sid;
if (((ache_v_sid > 0LL) && (!ache_u_name_is_var(ache_v_name)))) {
return ache_u_struct_ctor_native(ache_v_i, ache_v_sid);
}
int64_t ache_v_p = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_p;
int64_t ache_v_nargs = 0LL; (void)ache_v_nargs;
int64_t ache_v_q = ache_v_p; (void)ache_v_q;
while ((ache_v_q >= 0LL)) {
(void)(({ int64_t _v = ache_v_nargs; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_nargs = _v; _v; }));
(void)((ache_v_q = ache_arr_get(ache_v_nnext, ache_v_q)));
}
if ((ache_v_nargs > 6LL)) {
(void)(ache_u_fail_native("more than six arguments"));
}
int64_t ache_v_want = ache_u_native_arity(ache_v_name); (void)ache_v_want;
if (((ache_v_want >= 0LL) && (ache_v_want != ache_v_nargs))) {
(void)(ache_u_fail_native(ache_strcat("arity ", ache_v_name)));
}
int64_t ache_v_first = ache_v_next_slot; (void)ache_v_first;
(void)(({ int64_t _v = ache_v_next_slot; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(ache_v_nargs)); ache_v_next_slot = _v; _v; }));
int64_t ache_v_j = 0LL; (void)ache_v_j;
AcheArray* ache_v_kinds = ache_arr_of(6, (int64_t)(uintptr_t)(0LL), (int64_t)(uintptr_t)(0LL), (int64_t)(uintptr_t)(0LL), (int64_t)(uintptr_t)(0LL), (int64_t)(uintptr_t)(0LL), (int64_t)(uintptr_t)(0LL)); (void)ache_v_kinds;
while ((ache_v_p >= 0LL)) {
(void)(({ AcheArray* _a = ache_v_kinds; int64_t _i = ache_v_j; int64_t _v = (int64_t)(uintptr_t)(ache_u_expr_native(ache_v_p)); ache_arr_set(_a, _i, _v); _v; }));
(void)(ache_u_emit_copy_value(ache_arr_get(ache_v_kinds, ache_v_j)));
(void)(({ int64_t _a0 = ache_u_slot_disp(((int64_t)((uint64_t)(ache_v_first) + (uint64_t)(ache_v_j)))); int64_t _a1 = ache_v_rax; ache_u_emit_mov_store_rbp(_a0, _a1); }));
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
int64_t ache_v_k = ache_arr_get(ache_v_kinds, 0LL); (void)ache_v_k;
(void)((ache_v_j = 0LL));
while ((ache_v_j < ache_v_nargs)) {
(void)(({ int64_t _a0 = ache_u_arg_reg(ache_v_j); int64_t _a1 = ache_u_slot_disp(((int64_t)((uint64_t)(ache_v_first) + (uint64_t)(ache_v_j)))); ache_u_emit_mov_load_rbp(_a0, _a1); }));
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
if ((strcmp(ache_v_name, "len") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k == 2LL)) {
(void)(ache_u_call_rt(4LL));
}
else if (((ache_v_k == 3LL) || (ache_v_k == 4LL))) {
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rdi, 0LL));
}
else {
(void)(ache_u_fail_native("len type"));
}
}
else if ((strcmp(ache_v_name, "map_new") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 0LL));
(void)(ache_u_call_rt(28LL));
return 5LL;
}
else if ((strcmp(ache_v_name, "map_set") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 3LL));
(void)(ache_u_check_stmt_call(ache_v_name, ache_v_stmt_pos));
if ((((ache_v_k != 5LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL)) || (ache_arr_get(ache_v_kinds, 2LL) != 1LL))) {
(void)(ache_u_fail_native("map_set type"));
}
(void)(ache_u_call_rt(29LL));
return 7LL;
}
else if (((strcmp(ache_v_name, "map_get") == 0) || (strcmp(ache_v_name, "map_has") == 0))) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 5LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native(ache_strcat(ache_v_name, " type")));
}
if ((strcmp(ache_v_name, "map_get") == 0)) {
(void)(ache_u_call_rt(30LL));
}
else {
(void)(ache_u_call_rt(31LL));
return 6LL;
}
}
else if ((strcmp(ache_v_name, "map_len") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 5LL)) {
(void)(ache_u_fail_native("map_len type"));
}
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rdi, 0LL));
}
else if ((strcmp(ache_v_name, "map_keys") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 5LL)) {
(void)(ache_u_fail_native("map_keys type"));
}
(void)(ache_u_call_rt(32LL));
return 4LL;
}
else if ((strcmp(ache_v_name, "copy") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k == 2LL)) {
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
return 2LL;
}
if ((ache_v_k == 5LL)) {
(void)(ache_u_call_rt(35LL));
return 5LL;
}
if (((ache_v_k != 3LL) && (ache_v_k != 4LL))) {
(void)(ache_u_fail_native("copy type"));
}
(void)(ache_u_call_rt(18LL));
int64_t ache_v_dst = ache_u_save_result(); (void)ache_v_dst;
int64_t ache_v_idx_slot = ache_u_storage(); (void)ache_v_idx_slot;
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_mov_store_rbp(ache_v_idx_slot, ache_v_rax));
int64_t ache_v_top = ache_u_label_new(); (void)ache_v_top;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_label_define(ache_v_top));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_idx_slot));
(void)(({ int64_t _a0 = ache_v_rcx; int64_t _a1 = ache_u_slot_disp(ache_v_first); ache_u_emit_mov_load_rbp(_a0, _a1); }));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_done));
(void)(({ int64_t _a0 = ache_v_rdi; int64_t _a1 = ache_u_slot_disp(ache_v_first); ache_u_emit_mov_load_rbp(_a0, _a1); }));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, ache_v_idx_slot));
(void)(ache_u_call_rt(20LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_dst));
(void)(ache_u_call_rt(19LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_idx_slot));
(void)(ache_u_emit_add_imm8(ache_v_rax, 1LL));
(void)(ache_u_emit_mov_store_rbp(ache_v_idx_slot, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_top));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_dst));
return ache_v_k;
}
else if ((strcmp(ache_v_name, "push") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
(void)(ache_u_check_stmt_call(ache_v_name, ache_v_stmt_pos));
if ((((ache_v_k != 3LL) && (ache_v_k != 4LL)) || ({ int64_t _a0 = ache_arr_get(ache_v_kinds, 1LL); int64_t _a1 = ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(2LL))); (_a0 != _a1); }))) {
(void)(ache_u_fail_native("push type"));
}
(void)(ache_u_call_rt(19LL));
return 7LL;
}
else if ((strcmp(ache_v_name, "parse_float") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("parse_float type"));
}
(void)((ache_v_runtime_needed = true));
(void)(ache_u_emit_call(({ AcheArray* _a0 = ache_v_fn_labels; int64_t _a1 = ache_u_native_fn("ache_native_rt_parse_float"); ache_arr_get(_a0, _a1); })));
return 8LL;
}
else if ((strcmp(ache_v_name, "str_float") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 8LL)) {
(void)(ache_u_fail_native("str_float type"));
}
(void)((ache_v_runtime_needed = true));
(void)(ache_u_emit_call(({ AcheArray* _a0 = ache_v_fn_labels; int64_t _a1 = ache_u_native_fn("ache_native_rt_str_float"); ache_arr_get(_a0, _a1); })));
return 2LL;
}
else if ((((strcmp(ache_v_name, "is_nan") == 0) || (strcmp(ache_v_name, "is_inf") == 0)) || (strcmp(ache_v_name, "is_finite") == 0))) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 8LL)) {
(void)(ache_u_fail_native(ache_strcat(ache_v_name, " type")));
}
(void)((ache_v_runtime_needed = true));
(void)(ache_u_emit_call(({ AcheArray* _a0 = ache_v_fn_labels; int64_t _a1 = ache_u_native_fn(ache_strcat("ache_native_rt_", ache_v_name)); ache_arr_get(_a0, _a1); })));
return 6LL;
}
else if (((strcmp(ache_v_name, "floor") == 0) || (strcmp(ache_v_name, "ceil") == 0))) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 8LL)) {
(void)(ache_u_fail_native(ache_strcat(ache_v_name, " type")));
}
(void)((ache_v_runtime_needed = true));
(void)(ache_u_emit_call(({ AcheArray* _a0 = ache_v_fn_labels; int64_t _a1 = ache_u_native_fn(ache_concat(3, (const char*[]){"ache_native_rt_", ache_v_name, "_float"})); ache_arr_get(_a0, _a1); })));
return 8LL;
}
else if ((strcmp(ache_v_name, "abs") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k == 8LL)) {
(void)((ache_v_runtime_needed = true));
(void)(ache_u_emit_call(({ AcheArray* _a0 = ache_v_fn_labels; int64_t _a1 = ache_u_native_fn("ache_native_rt_abs_float"); ache_arr_get(_a0, _a1); })));
return 8LL;
}
if ((ache_v_k != 1LL)) {
(void)(ache_u_fail_native("abs type"));
}
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
int64_t ache_v_end = ache_u_label_new(); (void)ache_v_end;
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(13LL, ache_v_done));
(void)(ache_u_emit_neg_rr(ache_v_rax));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_u_trap("abs: overflow")));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_label_define(ache_v_end));
}
else if (((strcmp(ache_v_name, "min") == 0) || (strcmp(ache_v_name, "max") == 0))) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k == 8LL) && (ache_arr_get(ache_v_kinds, 1LL) == 8LL))) {
(void)((ache_v_runtime_needed = true));
(void)(ache_u_emit_call(({ AcheArray* _a0 = ache_v_fn_labels; int64_t _a1 = ache_u_native_fn(ache_concat(3, (const char*[]){"ache_native_rt_", ache_v_name, "_float"})); ache_arr_get(_a0, _a1); })));
return 8LL;
}
if (((ache_v_k != 1LL) || (ache_arr_get(ache_v_kinds, 1LL) != 1LL))) {
(void)(ache_u_fail_native(ache_strcat(ache_v_name, " type")));
}
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
(void)(ache_u_emit_cmp_rr(ache_v_rdi, ache_v_rsi));
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
if ((strcmp(ache_v_name, "min") == 0)) {
(void)(ache_u_emit_jcc(14LL, ache_v_done));
}
else {
(void)(ache_u_emit_jcc(13LL, ache_v_done));
}
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rsi));
(void)(ache_u_label_define(ache_v_done));
}
else if ((strcmp(ache_v_name, "sqrt") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 8LL)) {
(void)(ache_u_fail_native("sqrt type"));
}
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
int64_t ache_v_root = ache_u_label_new(); (void)ache_v_root;
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
(void)(ache_u_emit_mov_imm(ache_v_rcx, 9218868437227405312LL));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(5LL, ache_v_root));
(void)(ache_u_emit_test_rr(ache_v_rdi, ache_v_rdi));
(void)(ache_u_emit_jcc(13LL, ache_v_done));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
(void)(ache_u_emit_mov_imm(ache_v_rcx, 4503599627370495LL));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_done));
(void)(ache_u_label_define(ache_v_root));
(void)(ache_u_emit_movq_xmm_gp(0LL, ache_v_rdi));
(void)(ache_u_emit_sse_rr(0x51LL, 0LL, 0LL));
(void)(ache_u_emit_movq_gp_xmm(ache_v_rdi, 0LL));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
return 8LL;
}
else if ((strcmp(ache_v_name, "pop") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
(void)(ache_u_check_target(ache_v_name, ache_v_f));
if (((ache_v_k != 3LL) && (ache_v_k != 4LL))) {
(void)(ache_u_fail_native("pop type"));
}
(void)(ache_u_call_rt(86LL));
return ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(2LL)));
}
else if ((strcmp(ache_v_name, "remove_at") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
(void)(ache_u_check_target(ache_v_name, ache_v_f));
if ((((ache_v_k != 3LL) && (ache_v_k != 4LL)) || (ache_arr_get(ache_v_kinds, 1LL) != 1LL))) {
(void)(ache_u_fail_native("remove_at type"));
}
(void)(ache_u_call_rt(87LL));
return ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(2LL)));
}
else if ((strcmp(ache_v_name, "insert") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 3LL));
(void)(ache_u_check_stmt_call(ache_v_name, ache_v_stmt_pos));
(void)(ache_u_check_target(ache_v_name, ache_v_f));
if (((((ache_v_k != 3LL) && (ache_v_k != 4LL)) || (ache_arr_get(ache_v_kinds, 1LL) != 1LL)) || ({ int64_t _a0 = ache_arr_get(ache_v_kinds, 2LL); int64_t _a1 = ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(2LL))); (_a0 != _a1); }))) {
(void)(ache_u_fail_native("insert type"));
}
(void)(ache_u_call_rt(88LL));
return 7LL;
}
else if ((strcmp(ache_v_name, "clear") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
(void)(ache_u_check_stmt_call(ache_v_name, ache_v_stmt_pos));
(void)(ache_u_check_target(ache_v_name, ache_v_f));
if (((ache_v_k != 3LL) && (ache_v_k != 4LL))) {
(void)(ache_u_fail_native("clear type"));
}
(void)(ache_u_call_rt(89LL));
return 7LL;
}
else if ((strcmp(ache_v_name, "truncate") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
(void)(ache_u_check_stmt_call(ache_v_name, ache_v_stmt_pos));
(void)(ache_u_check_target(ache_v_name, ache_v_f));
if ((((ache_v_k != 3LL) && (ache_v_k != 4LL)) || (ache_arr_get(ache_v_kinds, 1LL) != 1LL))) {
(void)(ache_u_fail_native("truncate type"));
}
(void)(ache_u_call_rt(90LL));
return 7LL;
}
else if ((strcmp(ache_v_name, "swap") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 3LL));
(void)(ache_u_check_stmt_call(ache_v_name, ache_v_stmt_pos));
(void)(ache_u_check_target(ache_v_name, ache_v_f));
if (((((ache_v_k != 3LL) && (ache_v_k != 4LL)) || (ache_arr_get(ache_v_kinds, 1LL) != 1LL)) || (ache_arr_get(ache_v_kinds, 2LL) != 1LL))) {
(void)(ache_u_fail_native("swap type"));
}
(void)(ache_u_call_rt(91LL));
return 7LL;
}
else if ((strcmp(ache_v_name, "str") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 1LL)) {
(void)(ache_u_fail_native("str type"));
}
(void)(ache_u_call_rt(8LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "slice") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 3LL));
if (((ache_arr_get(ache_v_kinds, 1LL) != 1LL) || (ache_arr_get(ache_v_kinds, 2LL) != 1LL))) {
(void)(ache_u_fail_native("slice type"));
}
if (((ache_v_k == 3LL) || (ache_v_k == 4LL))) {
(void)(ache_u_call_rt(142LL));
return ache_v_k;
}
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("slice type"));
}
(void)(ache_u_call_rt(9LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "byte_at") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 1LL))) {
(void)(ache_u_fail_native("byte_at type"));
}
(void)(ache_u_call_rt(10LL));
}
else if ((strcmp(ache_v_name, "chr") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 1LL)) {
(void)(ache_u_fail_native("chr type"));
}
(void)(ache_u_call_rt(11LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "is_digit") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 1LL)) {
(void)(ache_u_fail_native("is_digit type"));
}
(void)(ache_u_call_rt(16LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "is_hex_digit") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 1LL)) {
(void)(ache_u_fail_native("is_hex_digit type"));
}
(void)(ache_u_call_rt(60LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "contains") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k == 2LL) && (ache_arr_get(ache_v_kinds, 1LL) == 2LL))) {
(void)(ache_u_call_rt(17LL));
return 6LL;
}
if ((((ache_v_k == 3LL) || (ache_v_k == 4LL)) && ({ int64_t _a0 = ache_arr_get(ache_v_kinds, 1LL); int64_t _a1 = ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(2LL))); (_a0 == _a1); }))) {
(void)(ache_u_emit_mov_imm32(ache_v_rdx, ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(3LL)))));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 0LL));
(void)(ache_u_call_rt(126LL));
return 6LL;
}
(void)(ache_u_fail_native("contains type"));
}
else if ((strcmp(ache_v_name, "index_of") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k == 2LL) && (ache_arr_get(ache_v_kinds, 1LL) == 2LL))) {
(void)(ache_u_call_rt(26LL));
}
else if ((((ache_v_k == 3LL) || (ache_v_k == 4LL)) && ({ int64_t _a0 = ache_arr_get(ache_v_kinds, 1LL); int64_t _a1 = ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(2LL))); (_a0 == _a1); }))) {
(void)(ache_u_emit_mov_imm32(ache_v_rdx, ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(3LL)))));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 1LL));
(void)(ache_u_call_rt(126LL));
}
else {
(void)(ache_u_fail_native("index_of type"));
}
}
else if ((strcmp(ache_v_name, "lower") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("lower type"));
}
(void)(ache_u_call_rt(33LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "replace") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 3LL));
if ((((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL)) || (ache_arr_get(ache_v_kinds, 2LL) != 2LL))) {
(void)(ache_u_fail_native("replace type"));
}
(void)(ache_u_call_rt(34LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "arg_count") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 0LL));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 16LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
}
else if ((strcmp(ache_v_name, "arg") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 1LL)) {
(void)(ache_u_fail_native("arg type"));
}
(void)(({ int64_t _a0 = ache_v_rcx; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 16LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_cmp_rr(ache_v_rdi, ache_v_rcx));
(void)(ache_u_emit_jcc(3LL, ache_u_trap("arg index out of bounds")));
(void)(({ int64_t _a0 = ache_v_rcx; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 24LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rcx, ache_v_rdi, 3LL, 0LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "read_file") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("read_file type"));
}
(void)(ache_u_call_rt(21LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "write_bytes") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 3LL))) {
(void)(ache_u_fail_native("write_bytes type"));
}
(void)(ache_u_call_rt(22LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "make_executable") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("make_executable type"));
}
(void)(ache_u_call_rt(23LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "file_exists") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("file_exists type"));
}
(void)(ache_u_call_rt(36LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "is_file") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("is_file type"));
}
(void)(ache_u_call_rt(37LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "file_size") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("file_size type"));
}
(void)(ache_u_call_rt(38LL));
return 1LL;
}
else if ((strcmp(ache_v_name, "remove_file") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("remove_file type"));
}
(void)(ache_u_call_rt(39LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "rename_file") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("rename_file type"));
}
(void)(ache_u_call_rt(40LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "file_readable") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("file_readable type"));
}
(void)(ache_u_call_rt(41LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "parse_int") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("parse_int type"));
}
(void)(ache_u_call_rt(42LL));
}
else if ((strcmp(ache_v_name, "starts_with") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("starts_with type"));
}
(void)(ache_u_call_rt(45LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "ends_with") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("ends_with type"));
}
(void)(ache_u_call_rt(46LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "is_alpha") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 1LL)) {
(void)(ache_u_fail_native("is_alpha type"));
}
(void)(ache_u_call_rt(47LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "is_space") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 1LL)) {
(void)(ache_u_fail_native("is_space type"));
}
(void)(ache_u_call_rt(48LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "upper") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("upper type"));
}
(void)(ache_u_call_rt(49LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "last_index_of") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k == 2LL) && (ache_arr_get(ache_v_kinds, 1LL) == 2LL))) {
(void)(ache_u_call_rt(52LL));
}
else if ((((ache_v_k == 3LL) || (ache_v_k == 4LL)) && ({ int64_t _a0 = ache_arr_get(ache_v_kinds, 1LL); int64_t _a1 = ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(2LL))); (_a0 == _a1); }))) {
(void)(ache_u_emit_mov_imm32(ache_v_rdx, ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(3LL)))));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 2LL));
(void)(ache_u_call_rt(126LL));
}
else {
(void)(ache_u_fail_native("last_index_of type"));
}
}
else if ((strcmp(ache_v_name, "index_of_from") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 3LL));
if ((((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL)) || (ache_arr_get(ache_v_kinds, 2LL) != 1LL))) {
(void)(ache_u_fail_native("index_of_from type"));
}
(void)(ache_u_call_rt(53LL));
}
else if ((strcmp(ache_v_name, "count") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k == 2LL) && (ache_arr_get(ache_v_kinds, 1LL) == 2LL))) {
(void)(ache_u_call_rt(55LL));
}
else if ((((ache_v_k == 3LL) || (ache_v_k == 4LL)) && ({ int64_t _a0 = ache_arr_get(ache_v_kinds, 1LL); int64_t _a1 = ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(2LL))); (_a0 == _a1); }))) {
(void)(ache_u_emit_mov_imm32(ache_v_rdx, ((int64_t)((uint64_t)(ache_v_k) - (uint64_t)(3LL)))));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 3LL));
(void)(ache_u_call_rt(126LL));
}
else {
(void)(ache_u_fail_native("count type"));
}
}
else if ((strcmp(ache_v_name, "repeat") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 1LL))) {
(void)(ache_u_fail_native("repeat type"));
}
(void)(ache_u_call_rt(56LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "trim") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("trim type"));
}
(void)(ache_u_call_rt(58LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "trim_chars") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("trim_chars type"));
}
(void)(ache_u_call_rt(59LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "pad_left") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 3LL));
if ((((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 1LL)) || (ache_arr_get(ache_v_kinds, 2LL) != 2LL))) {
(void)(ache_u_fail_native("pad_left type"));
}
(void)(ache_u_call_rt(62LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "pad_right") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 3LL));
if ((((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 1LL)) || (ache_arr_get(ache_v_kinds, 2LL) != 2LL))) {
(void)(ache_u_fail_native("pad_right type"));
}
(void)(ache_u_call_rt(65LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "fields") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("fields type"));
}
(void)(ache_u_call_rt(70LL));
return 4LL;
}
else if ((strcmp(ache_v_name, "path_join") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("path_join type"));
}
(void)(ache_u_call_rt(72LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "path_dir") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("path_dir type"));
}
(void)(ache_u_call_rt(73LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "path_base") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("path_base type"));
}
(void)(ache_u_call_rt(74LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "path_ext") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("path_ext type"));
}
(void)(ache_u_call_rt(75LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "path_stem") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("path_stem type"));
}
(void)(ache_u_call_rt(76LL));
return 2LL;
}
else if (((strcmp(ache_v_name, "now_ms") == 0) || (strcmp(ache_v_name, "monotonic_ms") == 0))) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 0LL));
if ((strcmp(ache_v_name, "now_ms") == 0)) {
(void)(ache_u_call_rt(78LL));
}
else {
(void)(ache_u_call_rt(81LL));
}
}
else if ((strcmp(ache_v_name, "sleep_ms") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
(void)(ache_u_check_stmt_call(ache_v_name, ache_v_stmt_pos));
if ((ache_v_k != 1LL)) {
(void)(ache_u_fail_native("sleep_ms type"));
}
(void)(ache_u_call_rt(84LL));
return 7LL;
}
else if ((strcmp(ache_v_name, "sort") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
(void)(ache_u_check_stmt_call(ache_v_name, ache_v_stmt_pos));
(void)(ache_u_check_target(ache_v_name, ache_v_f));
if ((ache_v_k != 3LL)) {
(void)(ache_u_fail_native("sort type"));
}
(void)(ache_u_call_rt(96LL));
return 7LL;
}
else if ((strcmp(ache_v_name, "sort_strings") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
(void)(ache_u_check_stmt_call(ache_v_name, ache_v_stmt_pos));
(void)(ache_u_check_target(ache_v_name, ache_v_f));
if ((ache_v_k != 4LL)) {
(void)(ache_u_fail_native("sort_strings type"));
}
(void)(ache_u_call_rt(97LL));
return 7LL;
}
else if ((strcmp(ache_v_name, "reverse") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
(void)(ache_u_check_stmt_call(ache_v_name, ache_v_stmt_pos));
(void)(ache_u_check_target(ache_v_name, ache_v_f));
if (((ache_v_k != 3LL) && (ache_v_k != 4LL))) {
(void)(ache_u_fail_native("reverse type"));
}
(void)(ache_u_call_rt(98LL));
return 7LL;
}
else if ((strcmp(ache_v_name, "env_get") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("env_get type"));
}
(void)(ache_u_call_rt(102LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "env_has") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("env_has type"));
}
(void)(ache_u_call_rt(103LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "env_set") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("env_set type"));
}
(void)(ache_u_call_rt(144LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "env_unset") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("env_unset type"));
}
(void)(ache_u_call_rt(145LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "cwd") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 0LL));
(void)(ache_u_call_rt(146LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "chdir") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("chdir type"));
}
(void)(ache_u_call_rt(147LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "pid") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 0LL));
(void)(ache_u_call_rt(148LL));
return 1LL;
}
else if ((strcmp(ache_v_name, "write_file") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("write_file type"));
}
(void)(ache_u_call_rt(104LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "append_file") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("append_file type"));
}
(void)(ache_u_call_rt(105LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "list_dir") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("list_dir type"));
}
(void)(ache_u_call_rt(110LL));
return 4LL;
}
else if ((strcmp(ache_v_name, "is_dir") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("is_dir type"));
}
(void)(ache_u_call_rt(111LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "mkdir") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("mkdir type"));
}
(void)(ache_u_call_rt(112LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "to_bytes") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("to_bytes type"));
}
(void)(ache_u_call_rt(113LL));
return 3LL;
}
else if ((strcmp(ache_v_name, "from_bytes") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 3LL)) {
(void)(ache_u_fail_native("from_bytes type"));
}
(void)(ache_u_call_rt(114LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "read_line") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 0LL));
(void)(ache_u_call_rt(120LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "read_stdin") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 0LL));
(void)(ache_u_call_rt(121LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "exit") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
(void)(ache_u_check_stmt_call(ache_v_name, ache_v_stmt_pos));
if ((ache_v_k != 1LL)) {
(void)(ache_u_fail_native("exit type"));
}
(void)(ache_u_emit_mov_imm32(ache_v_rax, 60LL));
(void)(ache_u_emit_syscall());
return 7LL;
}
else if (((strcmp(ache_v_name, "print") == 0) || (strcmp(ache_v_name, "eprint") == 0))) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
(void)(ache_u_check_stmt_call(ache_v_name, ache_v_stmt_pos));
if (((ache_v_k == 1LL) || (ache_v_k == 6LL))) {
(void)(ache_u_call_rt(8LL));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
}
else if ((ache_v_k == 8LL)) {
(void)((ache_v_runtime_needed = true));
(void)(ache_u_emit_call(({ AcheArray* _a0 = ache_v_fn_labels; int64_t _a1 = ache_u_native_fn("ache_native_rt_print_float"); ache_arr_get(_a0, _a1); })));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
}
else if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("print type"));
}
if ((strcmp(ache_v_name, "print") == 0)) {
(void)(ache_u_emit_mov_imm32(ache_v_rsi, 1LL));
}
else {
(void)(ache_u_emit_mov_imm32(ache_v_rsi, 2LL));
}
(void)(ache_u_call_rt(24LL));
return 7LL;
}
else if (((strcmp(ache_v_name, "is_lower") == 0) || (strcmp(ache_v_name, "is_upper") == 0))) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 1LL)) {
(void)(ache_u_fail_native(ache_strcat(ache_v_name, " type")));
}
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
if ((strcmp(ache_v_name, "is_lower") == 0)) {
(void)(ache_u_emit_add_imm8(ache_v_rax, -97LL));
}
else {
(void)(ache_u_emit_add_imm8(ache_v_rax, -65LL));
}
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 25LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(6LL, ache_v_rax));
return 6LL;
}
else if ((strcmp(ache_v_name, "gcd") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 1LL) || (ache_arr_get(ache_v_kinds, 1LL) != 1LL))) {
(void)(ache_u_fail_native("gcd type"));
}
(void)(ache_u_emit_abs_u(ache_v_rax, ache_v_rdi));
(void)(ache_u_emit_abs_u(ache_v_rcx, ache_v_rsi));
(void)(ache_u_emit_gcd_loop());
(void)(ache_u_emit_mov_imm(ache_v_rcx, 9223372036854775807LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(7LL, ache_u_trap("gcd: overflow")));
}
else if ((strcmp(ache_v_name, "lcm") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 1LL) || (ache_arr_get(ache_v_kinds, 1LL) != 1LL))) {
(void)(ache_u_fail_native("lcm type"));
}
int64_t ache_v_zero = ache_u_label_new(); (void)ache_v_zero;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_test_rr(ache_v_rdi, ache_v_rdi));
(void)(ache_u_emit_jcc(4LL, ache_v_zero));
(void)(ache_u_emit_test_rr(ache_v_rsi, ache_v_rsi));
(void)(ache_u_emit_jcc(4LL, ache_v_zero));
int64_t ache_v_ua = ache_u_storage(); (void)ache_v_ua;
int64_t ache_v_ub = ache_u_storage(); (void)ache_v_ub;
(void)(ache_u_emit_abs_u(ache_v_rax, ache_v_rdi));
(void)(ache_u_emit_mov_store_rbp(ache_v_ua, ache_v_rax));
(void)(ache_u_emit_abs_u(ache_v_rax, ache_v_rsi));
(void)(ache_u_emit_mov_store_rbp(ache_v_ub, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_ua));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_ub));
(void)(ache_u_emit_gcd_loop());
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_ua));
(void)(ache_u_emit_xor_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_div_rr(ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(ache_v_ua, ache_v_rax));
(void)(ache_u_emit_mov_imm(ache_v_rax, 9223372036854775807LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_ub));
(void)(ache_u_emit_xor_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_div_rr(ache_v_rcx));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_ua));
(void)(ache_u_emit_cmp_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_jcc(7LL, ache_u_trap("lcm: overflow")));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_ua));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_ub));
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_zero));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_label_define(ache_v_done));
}
else if ((strcmp(ache_v_name, "is_alnum") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 1LL)) {
(void)(ache_u_fail_native("is_alnum type"));
}
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
(void)(ache_u_emit_add_imm8(ache_v_rax, -48LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 9LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(6LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rdi));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 32LL));
(void)(ache_u_emit_or_rr(ache_v_rcx, ache_v_rdx));
(void)(ache_u_emit_add_imm8(ache_v_rcx, -97LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 25LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 0LL));
(void)(ache_u_emit_setcc(6LL, ache_v_rdx));
(void)(ache_u_emit_or_rr(ache_v_rax, ache_v_rdx));
return 6LL;
}
else if ((strcmp(ache_v_name, "capitalize") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("capitalize type"));
}
(void)(ache_u_call_rt(150LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "map_remove") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
(void)(ache_u_check_target(ache_v_name, ache_v_f));
if (((ache_v_k != 5LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("map_remove type"));
}
(void)(ache_u_call_rt(149LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "signum") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
int64_t ache_v_neg = ache_u_label_new(); (void)ache_v_neg;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
if ((ache_v_k == 8LL)) {
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
(void)(ache_u_emit_mov_imm(ache_v_rcx, 9223372036854775807LL));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_imm(ache_v_rcx, 9218868437227405312LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(7LL, ache_u_trap("signum: nan")));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_jcc(4LL, ache_v_done));
(void)(ache_u_emit_test_rr(ache_v_rdi, ache_v_rdi));
(void)(ache_u_emit_jcc(12LL, ache_v_neg));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_neg));
(void)(ache_u_emit_mov_imm(ache_v_rax, -1LL));
(void)(ache_u_label_define(ache_v_done));
return 1LL;
}
if ((ache_v_k != 1LL)) {
(void)(ache_u_fail_native("signum type"));
}
(void)(ache_u_emit_test_rr(ache_v_rdi, ache_v_rdi));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_jcc(4LL, ache_v_done));
(void)(ache_u_emit_jcc(12LL, ache_v_neg));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_neg));
(void)(ache_u_emit_mov_imm(ache_v_rax, -1LL));
(void)(ache_u_label_define(ache_v_done));
}
else if ((strcmp(ache_v_name, "clamp") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 3LL));
if ((((ache_v_k == 8LL) && (ache_arr_get(ache_v_kinds, 1LL) == 8LL)) && (ache_arr_get(ache_v_kinds, 2LL) == 8LL))) {
(void)((ache_v_runtime_needed = true));
int64_t ache_v_ordered = ache_u_label_new(); (void)ache_v_ordered;
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_u_slot_disp(((int64_t)((uint64_t)(ache_v_first) + (uint64_t)(1LL)))); ache_u_emit_mov_load_rbp(_a0, _a1); }));
(void)(ache_u_emit_mov_imm(ache_v_rcx, 9223372036854775807LL));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_imm(ache_v_rcx, 9218868437227405312LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(7LL, ache_v_ordered));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_u_slot_disp(((int64_t)((uint64_t)(ache_v_first) + (uint64_t)(2LL)))); ache_u_emit_mov_load_rbp(_a0, _a1); }));
(void)(ache_u_emit_mov_imm(ache_v_rcx, 9223372036854775807LL));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_imm(ache_v_rcx, 9218868437227405312LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(7LL, ache_v_ordered));
(void)(({ int64_t _a0 = ache_v_rdi; int64_t _a1 = ache_u_slot_disp(((int64_t)((uint64_t)(ache_v_first) + (uint64_t)(1LL)))); ache_u_emit_mov_load_rbp(_a0, _a1); }));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_slot_disp(((int64_t)((uint64_t)(ache_v_first) + (uint64_t)(2LL)))); ache_u_emit_mov_load_rbp(_a0, _a1); }));
(void)(ache_u_emit_call(({ AcheArray* _a0 = ache_v_fn_labels; int64_t _a1 = ache_u_native_fn("ache_native_rt_float_cmp"); ache_arr_get(_a0, _a1); })));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(15LL, ache_u_trap("clamp: lo > hi")));
(void)(ache_u_label_define(ache_v_ordered));
(void)(({ int64_t _a0 = ache_v_rdi; int64_t _a1 = ache_u_slot_disp(ache_v_first); ache_u_emit_mov_load_rbp(_a0, _a1); }));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_slot_disp(((int64_t)((uint64_t)(ache_v_first) + (uint64_t)(1LL)))); ache_u_emit_mov_load_rbp(_a0, _a1); }));
(void)(ache_u_emit_call(({ AcheArray* _a0 = ache_v_fn_labels; int64_t _a1 = ache_u_native_fn("ache_native_rt_max_float"); ache_arr_get(_a0, _a1); })));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_slot_disp(((int64_t)((uint64_t)(ache_v_first) + (uint64_t)(2LL)))); ache_u_emit_mov_load_rbp(_a0, _a1); }));
(void)(ache_u_emit_call(({ AcheArray* _a0 = ache_v_fn_labels; int64_t _a1 = ache_u_native_fn("ache_native_rt_min_float"); ache_arr_get(_a0, _a1); })));
return 8LL;
}
if ((((ache_v_k != 1LL) || (ache_arr_get(ache_v_kinds, 1LL) != 1LL)) || (ache_arr_get(ache_v_kinds, 2LL) != 1LL))) {
(void)(ache_u_fail_native("clamp type"));
}
(void)(ache_u_emit_cmp_rr(ache_v_rsi, ache_v_rdx));
(void)(ache_u_emit_jcc(15LL, ache_u_trap("clamp: lo > hi")));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdi));
int64_t ache_v_hi_check = ache_u_label_new(); (void)ache_v_hi_check;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rsi));
(void)(ache_u_emit_jcc(13LL, ache_v_hi_check));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rsi));
(void)(ache_u_label_define(ache_v_hi_check));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rdx));
(void)(ache_u_emit_jcc(14LL, ache_v_done));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rdx));
(void)(ache_u_label_define(ache_v_done));
}
else if ((strcmp(ache_v_name, "pow_int") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 1LL) || (ache_arr_get(ache_v_kinds, 1LL) != 1LL))) {
(void)(ache_u_fail_native("pow_int type"));
}
(void)(ache_u_emit_test_rr(ache_v_rsi, ache_v_rsi));
(void)(ache_u_emit_jcc(12LL, ache_u_trap("pow_int: negative exponent")));
int64_t ache_v_base_s = ache_u_storage(); (void)ache_v_base_s;
int64_t ache_v_exp_s = ache_u_storage(); (void)ache_v_exp_s;
int64_t ache_v_res_s = ache_u_storage(); (void)ache_v_res_s;
(void)(ache_u_emit_mov_store_rbp(ache_v_base_s, ache_v_rdi));
(void)(ache_u_emit_mov_store_rbp(ache_v_exp_s, ache_v_rsi));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_mov_store_rbp(ache_v_res_s, ache_v_rax));
int64_t ache_v_top = ache_u_label_new(); (void)ache_v_top;
int64_t ache_v_even = ache_u_label_new(); (void)ache_v_even;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_label_define(ache_v_top));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_exp_s));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_done));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 1LL));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_even));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_res_s));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_base_s));
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(0LL, ache_u_trap("pow_int: overflow")));
(void)(ache_u_emit_mov_store_rbp(ache_v_res_s, ache_v_rax));
(void)(ache_u_label_define(ache_v_even));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_exp_s));
(void)(ache_u_emit_shift_imm8(5LL, ache_v_rax, 1LL));
(void)(ache_u_emit_mov_store_rbp(ache_v_exp_s, ache_v_rax));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_top));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_base_s));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(0LL, ache_u_trap("pow_int: overflow")));
(void)(ache_u_emit_mov_store_rbp(ache_v_base_s, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_top));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_res_s));
}
else if ((strcmp(ache_v_name, "to_float") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 1LL)) {
(void)(ache_u_fail_native("to_float type"));
}
(void)(ache_u_emit_cvtsi2sd(0LL, ache_v_rdi));
(void)(ache_u_emit_movq_gp_xmm(ache_v_rax, 0LL));
return 8LL;
}
else if ((strcmp(ache_v_name, "to_int") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 8LL)) {
(void)(ache_u_fail_native("to_int type"));
}
(void)(ache_u_emit_movq_xmm_gp(0LL, ache_v_rdi));
(void)(ache_u_emit_mov_imm(ache_v_rcx, 4890909195324358656LL));
(void)(ache_u_emit_movq_xmm_gp(1LL, ache_v_rcx));
(void)(ache_u_emit_ucomisd(0LL, 1LL));
(void)(ache_u_emit_jcc(10LL, ache_u_trap("to_int out of range")));
(void)(ache_u_emit_jcc(3LL, ache_u_trap("to_int out of range")));
(void)(ache_u_emit_mov_imm(ache_v_rcx, -4332462841530417152LL));
(void)(ache_u_emit_movq_xmm_gp(1LL, ache_v_rcx));
(void)(ache_u_emit_ucomisd(0LL, 1LL));
(void)(ache_u_emit_jcc(2LL, ache_u_trap("to_int out of range")));
(void)(ache_u_emit_cvttsd2si(ache_v_rax, 0LL));
}
else if ((strcmp(ache_v_name, "map_get_or") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 3LL));
if ((((ache_v_k != 5LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL)) || (ache_arr_get(ache_v_kinds, 2LL) != 1LL))) {
(void)(ache_u_fail_native("map_get_or type"));
}
(void)(ache_u_call_rt(128LL));
}
else if ((strcmp(ache_v_name, "parse_int_or") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 1LL))) {
(void)(ache_u_fail_native("parse_int_or type"));
}
(void)(ache_u_call_rt(129LL));
}
else if ((strcmp(ache_v_name, "parse_float_or") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 8LL))) {
(void)(ache_u_fail_native("parse_float_or type"));
}
(void)((ache_v_runtime_needed = true));
(void)(ache_u_emit_call(({ AcheArray* _a0 = ache_v_fn_labels; int64_t _a1 = ache_u_native_fn("ache_native_rt_parse_float_or"); ache_arr_get(_a0, _a1); })));
return 8LL;
}
else if ((strcmp(ache_v_name, "mkdir_all") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("mkdir_all type"));
}
(void)(ache_u_call_rt(130LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "copy_file") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("copy_file type"));
}
(void)(ache_u_call_rt(131LL));
return 6LL;
}
else if ((strcmp(ache_v_name, "trim_start") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("trim_start type"));
}
(void)(ache_u_call_rt(132LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "trim_end") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("trim_end type"));
}
(void)(ache_u_call_rt(133LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "strip_prefix") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("strip_prefix type"));
}
(void)(ache_u_call_rt(134LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "strip_suffix") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("strip_suffix type"));
}
(void)(ache_u_call_rt(135LL));
return 2LL;
}
else if ((strcmp(ache_v_name, "split_once") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("split_once type"));
}
(void)(ache_u_call_rt(136LL));
return 4LL;
}
else if ((strcmp(ache_v_name, "rsplit_once") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("rsplit_once type"));
}
(void)(ache_u_call_rt(137LL));
return 4LL;
}
else if ((strcmp(ache_v_name, "lines") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("lines type"));
}
(void)(ache_u_call_rt(138LL));
return 4LL;
}
else if ((strcmp(ache_v_name, "map_values") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 5LL)) {
(void)(ache_u_fail_native("map_values type"));
}
(void)(ache_u_call_rt(139LL));
return 3LL;
}
else if ((strcmp(ache_v_name, "read_bytes") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("read_bytes type"));
}
(void)(ache_u_call_rt(140LL));
return 3LL;
}
else if ((strcmp(ache_v_name, "remove_dir") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 2LL)) {
(void)(ache_u_fail_native("remove_dir type"));
}
(void)(ache_u_call_rt(141LL));
return 6LL;
}
else if (((strcmp(ache_v_name, "trunc") == 0) || (strcmp(ache_v_name, "round") == 0))) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 1LL));
if ((ache_v_k != 8LL)) {
(void)(ache_u_fail_native(ache_strcat(ache_v_name, " type")));
}
(void)((ache_v_runtime_needed = true));
(void)(ache_u_emit_call(({ AcheArray* _a0 = ache_v_fn_labels; int64_t _a1 = ache_u_native_fn(ache_concat(3, (const char*[]){"ache_native_rt_", ache_v_name, "_float"})); ache_arr_get(_a0, _a1); })));
return 8LL;
}
else if ((strcmp(ache_v_name, "split") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 2LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("split type"));
}
(void)(ache_u_call_rt(143LL));
return 4LL;
}
else if ((strcmp(ache_v_name, "join") == 0)) {
(void)(ache_u_check_arity(ache_v_name, ache_v_nargs, 2LL));
if (((ache_v_k != 4LL) || (ache_arr_get(ache_v_kinds, 1LL) != 2LL))) {
(void)(ache_u_fail_native("join type"));
}
(void)(ache_u_call_rt(25LL));
return 2LL;
}
else {
if ((ache_v_init_phase == 1LL)) {
(void)(ache_u_fail_native(ache_strcat("function call in global initializer ", ache_v_name)));
}
int64_t ache_v_id = ache_u_native_fn(ache_v_name); (void)ache_v_id;
if (({ int64_t _a0 = ache_arr_get(ache_v_fn_counts, ache_v_id); int64_t _a1 = ache_v_nargs; (_a0 != _a1); })) {
(void)(ache_u_fail_native(ache_strcat("arity ", ache_v_name)));
}
(void)((ache_v_j = 0LL));
while ((ache_v_j < ache_v_nargs)) {
if (({ int64_t _a0 = ache_arr_get(ache_v_kinds, ache_v_j); int64_t _a1 = ({ AcheArray* _a0 = ache_v_param_kinds; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_fn_param_at, ache_v_id); int64_t _a1 = ache_v_j; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); }); (_a0 != _a1); })) {
(void)(ache_u_fail_native(ache_strcat("argument type ", ache_v_name)));
}
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
(void)(ache_u_emit_call(ache_arr_get(ache_v_fn_labels, ache_v_id)));
return ache_arr_get(ache_v_fn_types, ache_v_id);
}
return 1LL;
}
int64_t ache_u_float_literal_bits(__attribute__((unused)) const char* ache_v_text, __attribute__((unused)) bool ache_v_neg) {
int64_t ache_v_bits = ache_u_ache_native_cc_parse_float(ache_replace(ache_v_text, "_", "")); (void)ache_v_bits;
int64_t ache_v_mag = (ache_v_bits & 9223372036854775807LL); (void)ache_v_mag;
bool ache_v_nonzero = false; (void)ache_v_nonzero;
int64_t ache_v_i = 0LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_str_len(ache_v_text); (_a0 < _a1); })) {
int64_t ache_v_c = ache_byte_at(ache_v_text, ache_v_i); (void)ache_v_c;
if (((ache_v_c == 101LL) || (ache_v_c == 69LL))) {
(void)((ache_v_i = ache_str_len(ache_v_text)));
}
else {
if (((ache_v_c >= 49LL) && (ache_v_c <= 57LL))) {
(void)((ache_v_nonzero = true));
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
if ((ache_v_nonzero && ((ache_v_mag == 0LL) || (ache_v_mag == 9218868437227405312LL)))) {
(void)(ache_u_fail_native(ache_strcat("float literal out of range ", ache_v_text)));
}
if (ache_v_neg) {
(void)((ache_v_bits = ((int64_t)((uint64_t)(ache_v_bits) ^ (uint64_t)(INT64_MIN)))));
}
return ache_v_bits;
}
int64_t ache_u_match_int_value(__attribute__((unused)) int64_t ache_v_pat) {
bool ache_v_neg = false; (void)ache_v_neg;
int64_t ache_v_lit = ache_v_pat; (void)ache_v_lit;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_lit)), "un") == 0)) {
(void)((ache_v_neg = true));
(void)((ache_v_lit = ache_arr_get(ache_v_nchild, ache_v_lit)));
}
return ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_lit)); bool _a1 = ache_v_neg; ache_u_parse_int_literal(_a0, _a1); });
}
int64_t ache_u_match_native(__attribute__((unused)) int64_t ache_v_i) {
int64_t ache_v_scrut = ache_arr_get(ache_v_nchild, ache_v_i); (void)ache_v_scrut;
int64_t ache_v_sk = ache_u_expr_native(ache_v_scrut); (void)ache_v_sk;
if ((((((ache_v_sk != 1LL) && (ache_v_sk != 2LL)) && (ache_v_sk != 6LL)) && (ache_v_sk != 8LL)) && (ache_v_sk < 100000LL))) {
(void)(ache_u_fail_native("match scrutinee type"));
}
int64_t ache_v_slot = ache_u_save_result(); (void)ache_v_slot;
int64_t ache_v_end = ache_u_label_new(); (void)ache_v_end;
int64_t ache_v_rk = -1LL; (void)ache_v_rk;
int64_t ache_v_wild = 0LL; (void)ache_v_wild;
int64_t ache_v_seen_true = 0LL; (void)ache_v_seen_true;
int64_t ache_v_seen_false = 0LL; (void)ache_v_seen_false;
AcheMap* ache_v_seen_ints = ache_map_new(); (void)ache_v_seen_ints;
AcheMap* ache_v_seen_floats = ache_map_new(); (void)ache_v_seen_floats;
AcheMap* ache_v_seen_strs = ache_map_new(); (void)ache_v_seen_strs;
AcheArray* ache_v_covered = ache_arr_of(1, (int64_t)(uintptr_t)(0LL)); (void)ache_v_covered;
if ((ache_v_sk >= 100000LL)) {
int64_t ache_v_ci = 0LL; (void)ache_v_ci;
while (({ int64_t _a0 = ache_v_ci; int64_t _a1 = ache_arr_get(ache_v_enum_var_count, ((int64_t)((uint64_t)(ache_v_sk) - (uint64_t)(100000LL)))); (_a0 < _a1); })) {
(void)(ache_arr_push(ache_v_covered, (int64_t)(uintptr_t)(0LL)));
(void)(({ int64_t _v = ache_v_ci; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_ci = _v; _v; }));
}
}
int64_t ache_v_arm = ache_arr_get(ache_v_nnext, ache_v_scrut); (void)ache_v_arm;
if ((ache_v_arm < 0LL)) {
(void)(ache_u_fail_native("match with no arms"));
}
while ((ache_v_arm >= 0LL)) {
int64_t ache_v_pat = ache_arr_get(ache_v_nchild, ache_v_arm); (void)ache_v_pat;
int64_t ache_v_body = ache_arr_get(ache_v_nnext, ache_v_pat); (void)ache_v_body;
int64_t ache_v_next = ache_u_label_new(); (void)ache_v_next;
int64_t ache_v_saved = ache_v_live; (void)ache_v_saved;
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "ident") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pat)), "_") == 0))) {
(void)((ache_v_wild = 1LL));
if ((ache_arr_get(ache_v_nnext, ache_v_arm) >= 0LL)) {
(void)(ache_u_fail_native("wildcard arm comes last"));
}
}
else if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "field") == 0) || ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "call") == 0) && (strcmp(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_nkind; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_pat); ache_arr_get(_a0, _a1); })), "field") == 0)))) {
int64_t ache_v_f = ache_v_pat; (void)ache_v_f;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "call") == 0)) {
(void)((ache_v_f = ache_arr_get(ache_v_nchild, ache_v_pat)));
}
int64_t ache_v_base = ache_arr_get(ache_v_nchild, ache_v_f); (void)ache_v_base;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_base)), "ident") != 0)) {
(void)(ache_u_fail_native("match pattern"));
}
int64_t ache_v_eid = ache_u_find_enum(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_base))); (void)ache_v_eid;
if (((ache_v_eid == 0LL) || (ache_v_sk != ((int64_t)((uint64_t)(100000LL) + (uint64_t)(ache_v_eid)))))) {
(void)(ache_u_fail_native("match pattern type"));
}
int64_t ache_v_vidx = ({ int64_t _a0 = ache_v_eid; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)); ache_u_variant_index(_a0, _a1); }); (void)ache_v_vidx;
if ((ache_arr_get(ache_v_covered, ((int64_t)((uint64_t)(ache_v_vidx) + (uint64_t)(1LL)))) == 1LL)) {
(void)(ache_u_fail_native("duplicate match arm"));
}
(void)(({ AcheArray* _a = ache_v_covered; int64_t _i = ((int64_t)((uint64_t)(ache_v_vidx) + (uint64_t)(1LL))); int64_t _v = (int64_t)(uintptr_t)(1LL); ache_arr_set(_a, _i, _v); _v; }));
int64_t ache_v_pk = ({ AcheArray* _a0 = ache_v_var_kinds; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_enum_var_at, ache_v_eid); int64_t _a1 = ache_v_vidx; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); }); (void)ache_v_pk;
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_slot));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, ache_v_vidx));
(void)(ache_u_emit_jcc(5LL, ache_v_next));
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "call") == 0)) {
int64_t ache_v_bind = ache_arr_get(ache_v_nnext, ache_v_f); (void)ache_v_bind;
if (((((ache_v_pk == 0LL) || (ache_v_bind < 0LL)) || (ache_arr_get(ache_v_nnext, ache_v_bind) >= 0LL)) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_bind)), "ident") != 0))) {
(void)(ache_u_fail_native("match binding"));
}
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind)), "_") != 0)) {
(void)(ache_u_check_decl_name(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind))));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_slot));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 8LL));
(void)(ache_u_emit_copy_value(ache_v_pk));
(void)(({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_bind)); int64_t _a1 = ache_v_pk; int64_t _a2 = ache_u_save_result(); int64_t _a3 = 0LL; ache_u_native_local(_a0, _a1, _a2, _a3); }));
}
}
else if ((ache_v_pk != 0LL)) {
(void)(ache_u_fail_native(ache_strcat("variant needs a payload binding ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_f)))));
}
}
else if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "int") == 0) || (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "un") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pat)), "-") == 0)) && (strcmp(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_nkind; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_pat); ache_arr_get(_a0, _a1); })), "int") == 0)))) {
if ((ache_v_sk != 1LL)) {
(void)(ache_u_fail_native("match pattern type"));
}
int64_t ache_v_v = ache_u_match_int_value(ache_v_pat); (void)ache_v_v;
if (({ AcheMap* _a0 = ache_v_seen_ints; const char* _a1 = ache_str(ache_v_v); ache_map_has(_a0, _a1); })) {
(void)(ache_u_fail_native("duplicate match arm"));
}
(void)(({ AcheMap* _a0 = ache_v_seen_ints; const char* _a1 = ache_str(ache_v_v); int64_t _a2 = 1LL; ache_map_set(_a0, _a1, _a2); }));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_slot));
(void)(ache_u_emit_mov_imm(ache_v_rcx, ache_v_v));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(5LL, ache_v_next));
}
else if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "float") == 0) || (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "un") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pat)), "-") == 0)) && (strcmp(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_nkind; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_pat); ache_arr_get(_a0, _a1); })), "float") == 0)))) {
if ((ache_v_sk != 8LL)) {
(void)(ache_u_fail_native("match pattern type"));
}
bool ache_v_neg = false; (void)ache_v_neg;
int64_t ache_v_lit = ache_v_pat; (void)ache_v_lit;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "un") == 0)) {
(void)((ache_v_neg = true));
(void)((ache_v_lit = ache_arr_get(ache_v_nchild, ache_v_pat)));
}
int64_t ache_v_bits = ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_lit)); bool _a1 = ache_v_neg; ache_u_float_literal_bits(_a0, _a1); }); (void)ache_v_bits;
int64_t ache_v_key = ache_v_bits; (void)ache_v_key;
if (((ache_v_bits & 9223372036854775807LL) == 0LL)) {
(void)((ache_v_key = 0LL));
}
if (({ AcheMap* _a0 = ache_v_seen_floats; const char* _a1 = ache_str(ache_v_key); ache_map_has(_a0, _a1); })) {
(void)(ache_u_fail_native("duplicate match arm"));
}
(void)(({ AcheMap* _a0 = ache_v_seen_floats; const char* _a1 = ache_str(ache_v_key); int64_t _a2 = 1LL; ache_map_set(_a0, _a1, _a2); }));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_slot));
(void)(ache_u_load_float_operand(0LL, ache_v_rdi, 8LL));
(void)(ache_u_emit_mov_imm(ache_v_rsi, ache_v_bits));
(void)(ache_u_load_float_operand(1LL, ache_v_rsi, 8LL));
(void)(ache_u_emit_ucomisd(0LL, 1LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
(void)(ache_u_emit_setcc(11LL, ache_v_rcx));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_next));
}
else if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "string") == 0)) {
if ((ache_v_sk != 2LL)) {
(void)(ache_u_fail_native("match pattern type"));
}
const char* ache_v_pat_bytes = ache_u_literal_bytes(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pat))); (void)ache_v_pat_bytes;
if (ache_map_has(ache_v_seen_strs, ache_v_pat_bytes)) {
(void)(ache_u_fail_native("duplicate match arm"));
}
(void)(ache_map_set(ache_v_seen_strs, ache_v_pat_bytes, 1LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_slot));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool(ache_v_pat_bytes); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_call_rt(7LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_next));
}
else if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)), "bool") == 0)) {
if ((ache_v_sk != 6LL)) {
(void)(ache_u_fail_native("match pattern type"));
}
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_slot));
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_pat)), "true") == 0)) {
if ((ache_v_seen_true == 1LL)) {
(void)(ache_u_fail_native("duplicate match arm"));
}
(void)((ache_v_seen_true = 1LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 1LL));
}
else {
if ((ache_v_seen_false == 1LL)) {
(void)(ache_u_fail_native("duplicate match arm"));
}
(void)((ache_v_seen_false = 1LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 0LL));
}
(void)(ache_u_emit_jcc(5LL, ache_v_next));
}
else {
(void)(ache_u_fail_native(ache_strcat("match pattern ", ((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_pat)))));
}
int64_t ache_v_bk = ache_u_expr_native(ache_v_body); (void)ache_v_bk;
if ((ache_v_bk == 7LL)) {
(void)(ache_u_fail_native("match arm type"));
}
if ((ache_v_rk < 0LL)) {
(void)((ache_v_rk = ache_v_bk));
}
else if ((ache_v_bk != ache_v_rk)) {
(void)(ache_u_fail_native("match arm type"));
}
(void)(ache_u_locals_truncate_native(ache_v_saved));
(void)(ache_u_emit_jmp(ache_v_end));
(void)(ache_u_label_define(ache_v_next));
(void)((ache_v_arm = ache_arr_get(ache_v_nnext, ache_v_arm)));
}
if ((ache_v_wild == 0LL)) {
if ((ache_v_sk >= 100000LL)) {
int64_t ache_v_ci = 0LL; (void)ache_v_ci;
while (({ int64_t _a0 = ache_v_ci; int64_t _a1 = ache_arr_get(ache_v_enum_var_count, ((int64_t)((uint64_t)(ache_v_sk) - (uint64_t)(100000LL)))); (_a0 < _a1); })) {
if ((ache_arr_get(ache_v_covered, ((int64_t)((uint64_t)(ache_v_ci) + (uint64_t)(1LL)))) == 0LL)) {
(void)(ache_u_fail_native("match is not exhaustive"));
}
(void)(({ int64_t _v = ache_v_ci; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_ci = _v; _v; }));
}
}
else if ((((ache_v_sk != 6LL) || (ache_v_seen_true == 0LL)) || (ache_v_seen_false == 0LL))) {
(void)(ache_u_fail_native("match is not exhaustive"));
}
}
(void)(ache_u_emit_jmp(ache_u_trap("native runtime: IO, allocation or range error")));
(void)(ache_u_label_define(ache_v_end));
return ache_v_rk;
}
int64_t ache_u_expr_native(__attribute__((unused)) int64_t ache_v_i) {
int64_t ache_v_ok = ache_v_void_ok; (void)ache_v_ok;
(void)((ache_v_void_ok = 0LL));
const char* ache_v_k = ((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)); (void)ache_v_k;
const char* ache_v_s = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); (void)ache_v_s;
int64_t ache_v_a = ache_arr_get(ache_v_nchild, ache_v_i); (void)ache_v_a;
if ((strcmp(ache_v_k, "int") == 0)) {
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_u_as_int(ache_v_s); ache_u_emit_mov_imm(_a0, _a1); }));
}
else if ((strcmp(ache_v_k, "float") == 0)) {
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_u_float_literal_bits(ache_v_s, false); ache_u_emit_mov_imm(_a0, _a1); }));
return 8LL;
}
else if ((strcmp(ache_v_k, "string") == 0)) {
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_u_pool(ache_u_literal_bytes(ache_v_s)); ache_u_emit_lea_rip(_a0, _a1); }));
return 2LL;
}
else if ((strcmp(ache_v_k, "bool") == 0)) {
if ((strcmp(ache_v_s, "true") == 0)) {
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
}
else {
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
}
return 6LL;
}
else if ((strcmp(ache_v_k, "ident") == 0)) {
int64_t ache_v_id = ache_u_native_find(ache_v_s); (void)ache_v_id;
if ((ache_v_id > 0LL)) {
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_local_slots, ache_v_id); ache_u_emit_mov_load_rbp(_a0, _a1); }));
return ache_arr_get(ache_v_local_k, ache_v_id);
}
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = ((int64_t)((uint64_t)(64LL) - (uint64_t)(((int64_t)((uint64_t)(8LL) * (uint64_t)(ache_v_id)))))); ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
return ache_arr_get(ache_v_global_k, ((int64_t)(0 - (uint64_t)(ache_v_id))));
}
else if ((strcmp(ache_v_k, "field") == 0)) {
if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "ident") == 0) && (!ache_u_name_is_var(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a)))))) {
int64_t ache_v_eid = ache_u_find_enum(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a))); (void)ache_v_eid;
if ((ache_v_eid > 0LL)) {
int64_t ache_v_vidx = ache_u_variant_index(ache_v_eid, ache_v_s); (void)ache_v_vidx;
if ((({ AcheArray* _a0 = ache_v_var_kinds; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_enum_var_at, ache_v_eid); int64_t _a1 = ache_v_vidx; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); }) != 0LL)) {
(void)(ache_u_fail_native(ache_strcat("variant needs a payload ", ache_v_s)));
}
return ache_u_construct_enum(ache_v_eid, ache_v_vidx, -1LL);
}
if ((ache_u_find_struct(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a))) > 0LL)) {
(void)(ache_u_fail_native(ache_strcat("struct name as value ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a)))));
}
}
int64_t ache_v_bk = ache_u_expr_native(ache_v_a); (void)ache_v_bk;
if (((ache_v_bk < 100LL) || (ache_v_bk >= 100000LL))) {
(void)(ache_u_fail_native(ache_strcat("field of non-struct ", ache_v_s)));
}
int64_t ache_v_sid = ((int64_t)((uint64_t)(ache_v_bk) - (uint64_t)(100LL))); (void)ache_v_sid;
int64_t ache_v_fi = ache_u_field_index(ache_v_sid, ache_v_s); (void)ache_v_fi;
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, ((int64_t)((uint64_t)(ache_v_fi) * (uint64_t)(8LL)))));
return ({ AcheArray* _a0 = ache_v_field_kinds; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_struct_field_at, ache_v_sid); int64_t _a1 = ache_v_fi; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); });
}
else if ((strcmp(ache_v_k, "match") == 0)) {
return ache_u_match_native(ache_v_i);
}
else if ((strcmp(ache_v_k, "bin") == 0)) {
return ache_u_bin_native(ache_v_i);
}
else if ((strcmp(ache_v_k, "call") == 0)) {
return ache_u_call_native(ache_v_i, ache_v_ok);
}
else if ((strcmp(ache_v_k, "index") == 0)) {
int64_t ache_v_t = ache_u_array_address(ache_v_i); (void)ache_v_t;
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
return ache_v_t;
}
else if ((strcmp(ache_v_k, "array") == 0)) {
(void)(ache_u_call_rt(18LL));
int64_t ache_v_home = ache_u_save_result(); (void)ache_v_home;
int64_t ache_v_c = ache_v_a; (void)ache_v_c;
int64_t ache_v_t = 1LL; (void)ache_v_t;
bool ache_v_seen = false; (void)ache_v_seen;
while ((ache_v_c >= 0LL)) {
int64_t ache_v_e = ache_u_expr_native(ache_v_c); (void)ache_v_e;
if (((ache_v_e != 1LL) && (ache_v_e != 2LL))) {
(void)(ache_u_fail_native("array element type"));
}
if ((ache_v_seen && (ache_v_e != ache_v_t))) {
(void)(ache_u_fail_native("array element type"));
}
(void)((ache_v_seen = true));
(void)((ache_v_t = ache_v_e));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_home));
(void)(ache_u_call_rt(19LL));
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_home));
return ((int64_t)((uint64_t)(ache_v_t) + (uint64_t)(2LL)));
}
else if ((strcmp(ache_v_k, "un") == 0)) {
if (((strcmp(ache_v_s, "-") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "int") == 0))) {
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_u_match_int_value(ache_v_i); ache_u_emit_mov_imm(_a0, _a1); }));
return 1LL;
}
int64_t ache_v_t = ache_u_expr_native(ache_v_a); (void)ache_v_t;
if ((strcmp(ache_v_s, "!") == 0)) {
if ((ache_v_t != 6LL)) {
(void)(ache_u_fail_native("unary operand type"));
}
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
return 6LL;
}
if (((strcmp(ache_v_s, "-") == 0) && (ache_v_t == 8LL))) {
(void)(ache_u_emit_mov_imm(ache_v_rcx, INT64_MIN));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rcx));
return 8LL;
}
if ((ache_v_t != 1LL)) {
(void)(ache_u_fail_native("unary operand type"));
}
if ((strcmp(ache_v_s, "-") == 0)) {
(void)(ache_u_emit_neg_rr(ache_v_rax));
}
else if ((strcmp(ache_v_s, "~") == 0)) {
(void)(ache_u_emit_not_rr(ache_v_rax));
}
else {
(void)(ache_u_fail_native(ache_strcat("unary ", ache_v_s)));
}
}
else {
(void)(ache_u_fail_native(({ const char* _a1 = ache_v_k; const char* _a3 = ache_str(ache_arr_get(ache_v_nline, ache_v_i)); ache_concat(4, (const char*[]){"expression ", _a1, " at line ", _a3}); })));
}
return 1LL;
}
void ache_u_loop_native(__attribute__((unused)) int64_t ache_v_i) {
int64_t ache_v_saved = ache_v_live; (void)ache_v_saved;
int64_t ache_v_end_saved = ache_v_loop_end; (void)ache_v_end_saved;
int64_t ache_v_next_saved = ache_v_loop_next; (void)ache_v_next_saved;
int64_t ache_v_top = ache_u_label_new(); (void)ache_v_top;
(void)((ache_v_loop_end = ache_u_label_new()));
(void)((ache_v_loop_next = ache_u_label_new()));
int64_t ache_v_a = ache_arr_get(ache_v_nchild, ache_v_i); (void)ache_v_a;
int64_t ache_v_index_slot = 0LL; (void)ache_v_index_slot;
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)), "while") == 0)) {
(void)(ache_u_label_define(ache_v_top));
if ((ache_u_expr_native(ache_v_a) != 6LL)) {
(void)(ache_u_fail_native("while condition type"));
}
(void)(ache_u_when_zero(ache_v_loop_end));
}
else {
(void)(ache_u_check_decl_name(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i))));
bool ache_v_range = ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_a)), "bin") == 0) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_a)), "..") == 0)); (void)ache_v_range;
int64_t ache_v_kind = 1LL; (void)ache_v_kind;
int64_t ache_v_arr = 0LL; (void)ache_v_arr;
int64_t ache_v_snap = 0LL; (void)ache_v_snap;
if (ache_v_range) {
if ((ache_u_expr_native(ache_arr_get(ache_v_nchild, ache_v_a)) != 1LL)) {
(void)(ache_u_fail_native("range bound type"));
}
(void)((ache_v_index_slot = ache_u_save_result()));
if ((ache_u_expr_native(({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_a); ache_arr_get(_a0, _a1); })) != 1LL)) {
(void)(ache_u_fail_native("range bound type"));
}
}
else {
int64_t ache_v_t = ache_u_expr_native(ache_v_a); (void)ache_v_t;
if (((ache_v_t != 3LL) && (ache_v_t != 4LL))) {
(void)(ache_u_fail_native("for iterable"));
}
(void)((ache_v_kind = ((int64_t)((uint64_t)(ache_v_t) - (uint64_t)(2LL)))));
(void)((ache_v_arr = ache_u_save_result()));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)((ache_v_index_slot = ache_u_save_result()));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_arr));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
}
int64_t ache_v_limit = ache_u_save_result(); (void)ache_v_limit;
if ((!ache_v_range)) {
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_limit));
(void)(ache_u_emit_imul_imm8(ache_v_rdi, ache_v_rdi, 8LL));
(void)(ache_u_call_rt(2LL));
(void)((ache_v_snap = ache_u_save_result()));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_snap));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_arr));
(void)(ache_u_emit_mov_load_mem(ache_v_rsi, ache_v_rax, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, ache_v_limit));
(void)(ache_u_emit_imul_imm8(ache_v_rdx, ache_v_rdx, 8LL));
(void)(ache_u_call_rt(3LL));
}
(void)(ache_u_label_define(ache_v_top));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, ache_v_index_slot));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_limit));
(void)(ache_u_emit_cmp_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_loop_end));
if (ache_v_range) {
(void)(({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); int64_t _a1 = 1LL; int64_t _a2 = ache_v_index_slot; int64_t _a3 = 0LL; ache_u_native_local(_a0, _a1, _a2, _a3); }));
}
else {
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_snap));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, ache_v_index_slot));
(void)(ache_u_emit_lea_indexed(ache_v_rax, ache_v_rdi, ache_v_rsi, 3LL, 0LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); int64_t _a1 = ache_v_kind; int64_t _a2 = ache_u_save_result(); int64_t _a3 = 0LL; ache_u_native_local(_a0, _a1, _a2, _a3); }));
}
}
(void)(ache_u_stmt_native(ache_arr_get(ache_v_nnext, ache_v_a)));
(void)(ache_u_label_define(ache_v_loop_next));
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)), "for") == 0)) {
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_index_slot));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(ache_v_index_slot, ache_v_rax));
}
(void)(ache_u_emit_jmp(ache_v_top));
(void)(ache_u_label_define(ache_v_loop_end));
(void)((ache_v_loop_end = ache_v_end_saved));
(void)((ache_v_loop_next = ache_v_next_saved));
(void)(ache_u_locals_truncate_native(ache_v_saved));
}
void ache_u_stmt_native(__attribute__((unused)) int64_t ache_v_i) {
const char* ache_v_k = ((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)); (void)ache_v_k;
int64_t ache_v_a = ache_arr_get(ache_v_nchild, ache_v_i); (void)ache_v_a;
if ((strcmp(ache_v_k, "block") == 0)) {
int64_t ache_v_saved = ache_v_live; (void)ache_v_saved;
int64_t ache_v_c = ache_v_a; (void)ache_v_c;
while ((ache_v_c >= 0LL)) {
(void)(ache_u_stmt_native(ache_v_c));
(void)((ache_v_c = ache_arr_get(ache_v_nnext, ache_v_c)));
}
(void)(ache_u_locals_truncate_native(ache_v_saved));
}
else if ((strcmp(ache_v_k, "let") == 0)) {
(void)(ache_u_check_decl_name(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i))));
(void)(ache_u_native_check_assign_alias(ache_v_a, " "));
if (((ache_arr_get(ache_v_nflag, ache_v_i) == 1LL) && ache_u_native_aliases_immutable(ache_v_a, " "))) {
(void)(ache_u_fail_native(ache_concat(3, (const char*[]){"cannot bind a mutable alias of an " "immutable value to '", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)), "'"})));
}
int64_t ache_v_t = ache_u_expr_native(ache_v_a); (void)ache_v_t;
if ((ache_v_t == 7LL)) {
(void)(ache_u_fail_native("void value"));
}
(void)(ache_u_emit_copy_value(ache_v_t));
(void)(({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); int64_t _a1 = ache_v_t; int64_t _a2 = ache_u_save_result(); int64_t _a3 = ache_arr_get(ache_v_nflag, ache_v_i); ache_u_native_local(_a0, _a1, _a2, _a3); }));
}
else if ((strcmp(ache_v_k, "expr") == 0)) {
(void)((ache_v_void_ok = 1LL));
(void)(ache_u_expr_native(ache_v_a));
(void)((ache_v_void_ok = 0LL));
}
else if ((strcmp(ache_v_k, "return") == 0)) {
if ((ache_v_a >= 0LL)) {
if ((ache_v_cur_ret == 7LL)) {
(void)((ache_v_void_ok = 1LL));
}
int64_t ache_v_t = ache_u_expr_native(ache_v_a); (void)ache_v_t;
(void)((ache_v_void_ok = 0LL));
if ((ache_v_t != ache_v_cur_ret)) {
(void)(ache_u_fail_native("return type"));
}
(void)(ache_u_emit_copy_value(ache_v_cur_ret));
}
else {
if ((ache_v_cur_ret != 7LL)) {
(void)(ache_u_fail_native("return type"));
}
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
}
(void)(ache_u_emit_epilogue());
}
else if ((strcmp(ache_v_k, "if") == 0)) {
int64_t ache_v_alt = ache_u_label_new(); (void)ache_v_alt;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
if ((ache_u_expr_native(ache_v_a) != 6LL)) {
(void)(ache_u_fail_native("if condition type"));
}
(void)(ache_u_when_zero(ache_v_alt));
(void)(ache_u_stmt_native(ache_arr_get(ache_v_nnext, ache_v_a)));
(void)(ache_u_emit_jmp(ache_v_done));
(void)(ache_u_label_define(ache_v_alt));
if ((({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nnext, ache_v_a); ache_arr_get(_a0, _a1); }) >= 0LL)) {
(void)(ache_u_stmt_native(({ AcheArray* _a0 = ache_v_nnext; int64_t _a1 = ache_arr_get(ache_v_nnext, ache_v_a); ache_arr_get(_a0, _a1); })));
}
(void)(ache_u_label_define(ache_v_done));
}
else if (((strcmp(ache_v_k, "while") == 0) || (strcmp(ache_v_k, "for") == 0))) {
(void)(ache_u_loop_native(ache_v_i));
}
else if (((strcmp(ache_v_k, "break") == 0) && (ache_v_loop_end >= 0LL))) {
(void)(ache_u_emit_jmp(ache_v_loop_end));
}
else if (((strcmp(ache_v_k, "continue") == 0) && (ache_v_loop_next >= 0LL))) {
(void)(ache_u_emit_jmp(ache_v_loop_next));
}
else {
(void)(ache_u_fail_native(ache_strcat("statement ", ache_v_k)));
}
}
void ache_u_native_time() {
int64_t ache_v_sleep_fail = ache_u_label_new(); (void)ache_v_sleep_fail;
if ((ache_arr_get(ache_v_rt_used, 78LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 78LL)));
(void)(({ int64_t _a0 = 0LL; int64_t _a1 = ache_arr_get(ache_v_rt, 79LL); int64_t _a2 = ache_arr_get(ache_v_rt, 80LL); ache_u_emit_clock_ms(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 79LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 79LL)));
const char* ache_v_msg_now_fail = "now_ms: clock failed\n"; (void)ache_v_msg_now_fail;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg_now_fail); int64_t _a1 = ache_str_len(ache_v_msg_now_fail); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 80LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 80LL)));
const char* ache_v_msg_now_range = "now_ms: out of range\n"; (void)ache_v_msg_now_range;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg_now_range); int64_t _a1 = ache_str_len(ache_v_msg_now_range); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 81LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 81LL)));
(void)(({ int64_t _a0 = 1LL; int64_t _a1 = ache_arr_get(ache_v_rt, 82LL); int64_t _a2 = ache_arr_get(ache_v_rt, 83LL); ache_u_emit_clock_ms(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 82LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 82LL)));
const char* ache_v_msg_mono_fail = "monotonic_ms: clock failed\n"; (void)ache_v_msg_mono_fail;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg_mono_fail); int64_t _a1 = ache_str_len(ache_v_msg_mono_fail); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 83LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 83LL)));
const char* ache_v_msg_mono_range = "monotonic_ms: out of range\n"; (void)ache_v_msg_mono_range;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg_mono_range); int64_t _a1 = ache_str_len(ache_v_msg_mono_range); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 84LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 84LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 85LL); int64_t _a1 = ache_v_sleep_fail; ache_u_emit_sleep_ms(_a0, _a1); }));
}
if ((ache_arr_get(ache_v_rt_used, 85LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 85LL)));
const char* ache_v_msg_sleep_neg = "sleep_ms: negative duration\n"; (void)ache_v_msg_sleep_neg;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg_sleep_neg); int64_t _a1 = ache_str_len(ache_v_msg_sleep_neg); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
(void)(ache_u_label_define(ache_v_sleep_fail));
const char* ache_v_msg_sleep_fail = "sleep_ms: sleep failed\n"; (void)ache_v_msg_sleep_fail;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg_sleep_fail); int64_t _a1 = ache_str_len(ache_v_msg_sleep_fail); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
}
void ache_u_emit_sift_down_int() {
int64_t ache_v_loop_top = ache_u_label_new(); (void)ache_v_loop_top;
int64_t ache_v_chosen = ache_u_label_new(); (void)ache_v_chosen;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_label_define(ache_v_loop_top));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_done));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_chosen));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -48LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_inc_rr(ache_v_rcx));
(void)(ache_u_emit_mov_load_indexed(ache_v_rcx, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_chosen));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_chosen));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -48LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rcx, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_done));
(void)(ache_u_emit_elem_swap(-16LL, -32LL, -48LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_loop_top));
(void)(ache_u_label_define(ache_v_done));
}
void ache_u_emit_heapsort(__attribute__((unused)) int64_t ache_v_is_string) {
(void)(ache_u_emit_prologue(6LL));
(void)(ache_u_emit_spill_args(1LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_shift_imm8(5LL, ache_v_rax, 1LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
int64_t ache_v_heapify = ache_u_label_new(); (void)ache_v_heapify;
int64_t ache_v_extract = ache_u_label_new(); (void)ache_v_extract;
int64_t ache_v_sorted = ache_u_label_new(); (void)ache_v_sorted;
(void)(ache_u_label_define(ache_v_heapify));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_extract));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
if ((ache_v_is_string == 1LL)) {
(void)(ache_u_emit_sift_down());
}
else {
(void)(ache_u_emit_sift_down_int());
}
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_heapify));
(void)(ache_u_label_define(ache_v_extract));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
int64_t ache_v_extract_loop = ache_u_label_new(); (void)ache_v_extract_loop;
(void)(ache_u_label_define(ache_v_extract_loop));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 1LL));
(void)(ache_u_emit_jcc(12LL, ache_v_sorted));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_elem_swap(-16LL, -48LL, -24LL));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
if ((ache_v_is_string == 1LL)) {
(void)(ache_u_emit_sift_down());
}
else {
(void)(ache_u_emit_sift_down_int());
}
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_extract_loop));
(void)(ache_u_label_define(ache_v_sorted));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_epilogue());
}
void ache_u_native_sort() {
if ((ache_arr_get(ache_v_rt_used, 96LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 96LL)));
(void)(ache_u_emit_heapsort(0LL));
}
if ((ache_arr_get(ache_v_rt_used, 97LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 97LL)));
(void)(ache_u_emit_heapsort(1LL));
}
if ((ache_arr_get(ache_v_rt_used, 98LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 98LL)));
(void)(ache_u_emit_prologue(3LL));
(void)(ache_u_emit_spill_args(1LL));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
int64_t ache_v_swap_loop = ache_u_label_new(); (void)ache_v_swap_loop;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_label_define(ache_v_swap_loop));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_done));
(void)(ache_u_emit_elem_swap(-8LL, -16LL, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_swap_loop));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_epilogue());
}
}
void ache_u_native_stdin() {
int64_t ache_v_body = ache_u_label_new(); (void)ache_v_body;
if ((ache_arr_get(ache_v_rt_used, 120LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 120LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 0LL));
(void)(ache_u_emit_jmp(ache_v_body));
}
if ((ache_arr_get(ache_v_rt_used, 121LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 121LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 1LL));
(void)(ache_u_label_define(ache_v_body));
(void)(ache_u_emit_prologue(10LL));
(void)(ache_u_emit_mov_store_rbp(-8LL, ache_v_rdi));
int64_t ache_v_have_state = ache_u_label_new(); (void)ache_v_have_state;
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 64LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_have_state));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 32LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 8192LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 0LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 8192LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 24LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 64LL; ache_u_emit_mov_store_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_label_define(ache_v_have_state));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 256LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 256LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
int64_t ache_v_scan = ache_u_label_new(); (void)ache_v_scan;
int64_t ache_v_scan_loop = ache_u_label_new(); (void)ache_v_scan_loop;
int64_t ache_v_scan_next = ache_u_label_new(); (void)ache_v_scan_next;
int64_t ache_v_seg_done = ache_u_label_new(); (void)ache_v_seg_done;
int64_t ache_v_append = ache_u_label_new(); (void)ache_v_append;
int64_t ache_v_grow = ache_u_label_new(); (void)ache_v_grow;
int64_t ache_v_grow_loop = ache_u_label_new(); (void)ache_v_grow_loop;
int64_t ache_v_copy_seg = ache_u_label_new(); (void)ache_v_copy_seg;
int64_t ache_v_refill = ache_u_label_new(); (void)ache_v_refill;
int64_t ache_v_read_loop = ache_u_label_new(); (void)ache_v_read_loop;
int64_t ache_v_finish = ache_u_label_new(); (void)ache_v_finish;
int64_t ache_v_nul_trap = ache_u_label_new(); (void)ache_v_nul_trap;
int64_t ache_v_read_error = ache_u_label_new(); (void)ache_v_read_error;
(void)(ache_u_label_define(ache_v_scan));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-80LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rcx, 16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rcx, 8LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rdx));
(void)(ache_u_emit_jcc(3LL, ache_v_refill));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_scan_loop));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rcx, 8LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rdx));
(void)(ache_u_emit_jcc(3LL, ache_v_seg_done));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rcx, 0LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rdi, ache_v_rax, 0LL, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_nul_trap));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 10LL));
(void)(ache_u_emit_jcc(5LL, ache_v_scan_next));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_scan_next));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_mov_store_rbp(-80LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_append));
(void)(ache_u_label_define(ache_v_scan_next));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_scan_loop));
(void)(ache_u_label_define(ache_v_seg_done));
(void)(ache_u_label_define(ache_v_append));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rcx, 16LL));
(void)(ache_u_emit_sub_rr(ache_v_rax, ache_v_rdx));
(void)(ache_u_emit_mov_store_rbp(-56LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -56LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(7LL, ache_v_grow));
(void)(ache_u_emit_jmp(ache_v_copy_seg));
(void)(ache_u_label_define(ache_v_grow));
(void)(ache_u_emit_mov_store_rbp(-64LL, ache_v_rcx));
(void)(ache_u_label_define(ache_v_grow_loop));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -64LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 0LL));
(void)(ache_u_emit_jcc(14LL, ache_u_trap("out of memory")));
(void)(ache_u_emit_mov_store_rbp(-64LL, ache_v_rcx));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(7LL, ache_v_grow_loop));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -64LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-72LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -32LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -72LL));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -64LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_copy_seg));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rsi, ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rcx, 16LL));
(void)(ache_u_emit_add_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -56LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -56LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 16LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -80LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_finish));
(void)(ache_u_emit_jmp(ache_v_scan));
(void)(ache_u_label_define(ache_v_refill));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 8LL, ache_v_rax));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 16LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_read_loop));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rdi, ache_v_rdi));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rsi, ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rcx, 24LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_cmp_imm8(ache_v_rax, -4LL));
(void)(ache_u_emit_jcc(4LL, ache_v_read_loop));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(8LL, ache_v_read_error));
(void)(ache_u_emit_jcc(4LL, ache_v_finish));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 8LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_scan));
(void)(ache_u_label_define(ache_v_finish));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_nul_trap));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_arr_get(ache_v_rt, 122LL)));
(void)(ache_u_emit_jmp(ache_arr_get(ache_v_rt, 124LL)));
(void)(ache_u_label_define(ache_v_read_error));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_arr_get(ache_v_rt, 123LL)));
(void)(ache_u_emit_jmp(ache_arr_get(ache_v_rt, 125LL)));
}
if ((ache_arr_get(ache_v_rt_used, 122LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 122LL)));
const char* ache_v_line_nul = "read_line: NUL byte in input\n"; (void)ache_v_line_nul;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_line_nul); int64_t _a1 = ache_str_len(ache_v_line_nul); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 124LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 124LL)));
const char* ache_v_all_nul = "read_stdin: NUL byte in input\n"; (void)ache_v_all_nul;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_all_nul); int64_t _a1 = ache_str_len(ache_v_all_nul); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 123LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 123LL)));
const char* ache_v_line_err = "read_line: cannot read stdin\n"; (void)ache_v_line_err;
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool(ache_v_line_err); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(({ int64_t _a0 = ache_v_rdx; int64_t _a1 = ache_str_len(ache_v_line_err); ache_u_emit_mov_imm32(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 60LL));
(void)(ache_u_emit_syscall());
}
if ((ache_arr_get(ache_v_rt_used, 125LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 125LL)));
const char* ache_v_all_err = "read_stdin: cannot read stdin\n"; (void)ache_v_all_err;
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool(ache_v_all_err); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(({ int64_t _a0 = ache_v_rdx; int64_t _a1 = ache_str_len(ache_v_all_err); ache_u_emit_mov_imm32(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 60LL));
(void)(ache_u_emit_syscall());
}
}
void ache_u_emit_push_piece(__attribute__((unused)) int64_t ache_v_arr_slot, __attribute__((unused)) int64_t ache_v_src_slot, __attribute__((unused)) int64_t ache_v_len_slot, __attribute__((unused)) int64_t ache_v_piece_slot) {
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_len_slot));
(void)(ache_u_emit_inc_rr(ache_v_rdi));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(ache_v_piece_slot, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, ache_v_src_slot));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, ache_v_len_slot));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_piece_slot));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_len_slot));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_arr_slot));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, ache_v_piece_slot));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 19LL)));
}
void ache_u_native_split() {
if ((ache_arr_get(ache_v_rt_used, 143LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 143LL)));
(void)(ache_u_emit_prologue(9LL));
(void)(ache_u_emit_spill_args(2LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 18LL)));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_r8, -8LL));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_r8, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_split_done = ache_u_label_new(); (void)ache_v_split_done;
(void)(ache_u_emit_jcc(4LL, ache_v_split_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_split_loop = ache_u_label_new(); (void)ache_v_split_loop;
(void)(ache_u_emit_jcc(5LL, ache_v_split_loop));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_mov_store_rbp(-56LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_store_rbp(-64LL, ache_v_rax));
(void)(ache_u_emit_push_piece(-24LL, -56LL, -64LL, -72LL));
(void)(ache_u_emit_jmp(ache_v_split_done));
(void)(ache_u_label_define(ache_v_split_loop));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-56LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 26LL)));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_split_last = ache_u_label_new(); (void)ache_v_split_last;
(void)(ache_u_emit_jcc(12LL, ache_v_split_last));
(void)(ache_u_emit_mov_store_rbp(-64LL, ache_v_rax));
(void)(ache_u_emit_push_piece(-24LL, -56LL, -64LL, -72LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -48LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_split_loop));
(void)(ache_u_label_define(ache_v_split_last));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -56LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_store_rbp(-64LL, ache_v_rax));
(void)(ache_u_emit_push_piece(-24LL, -56LL, -64LL, -72LL));
(void)(ache_u_label_define(ache_v_split_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_epilogue());
}
}
void ache_u_native_arrays() {
if ((ache_arr_get(ache_v_rt_used, 18LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 18LL)));
(void)(ache_u_emit_prologue(0LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 24LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_xor_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_mov_store_mem(ache_v_rax, 0LL, ache_v_rcx));
(void)(ache_u_emit_mov_store_mem(ache_v_rax, 8LL, ache_v_rcx));
(void)(ache_u_emit_mov_store_mem(ache_v_rax, 16LL, ache_v_rcx));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 142LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 142LL)));
(void)(ache_u_emit_prologue(5LL));
(void)(ache_u_emit_spill_args(3LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_u_trap("slice out of bounds")));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_cmp_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_u_trap("slice out of bounds")));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rdi, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(15LL, ache_u_trap("slice out of bounds")));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 24LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_sub_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rcx));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rax, 0LL, ache_v_rcx));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
int64_t ache_v_cap_ok = ache_u_label_new(); (void)ache_v_cap_ok;
(void)(ache_u_emit_jcc(14LL, ache_v_cap_ok));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_label_define(ache_v_cap_ok));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rax, 8LL, ache_v_rcx));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rcx));
(void)(ache_u_emit_imul_imm8(ache_v_rdi, ache_v_rdi, 8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 16LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rsi, ache_v_rcx, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_imul_imm8(ache_v_rcx, ache_v_rcx, 8LL));
(void)(ache_u_emit_add_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -40LL));
(void)(ache_u_emit_imul_imm8(ache_v_rdx, ache_v_rdx, 8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 19LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 19LL)));
(void)(ache_u_emit_prologue(4LL));
(void)(ache_u_emit_spill_args(2LL));
int64_t ache_v_enough = ache_u_label_new(); (void)ache_v_enough;
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rdi, 0LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rdi, 8LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(2LL, ache_v_enough));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rcx, 16777216LL));
(void)(ache_u_emit_jcc(3LL, ache_u_trap("native runtime: array too large")));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_add_imm8(ache_v_rcx, 8LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rdi, 8LL, ache_v_rcx));
(void)(ache_u_emit_imul_imm8(ache_v_rdi, ache_v_rcx, 8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rsi, ache_v_rcx, 16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rcx, 0LL));
(void)(ache_u_emit_imul_imm8(ache_v_rdx, ache_v_rdx, 8LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 16LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_label_define(ache_v_enough));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rax, 0LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rax, 16LL));
(void)(ache_u_emit_mov_store_indexed(ache_v_rdx, ache_v_rcx, 3LL, 0LL, ache_v_rsi));
(void)(ache_u_emit_inc_rr(ache_v_rcx));
(void)(ache_u_emit_mov_store_mem(ache_v_rax, 0LL, ache_v_rcx));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 20LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 20LL)));
int64_t ache_v_outside = ache_u_label_new(); (void)ache_v_outside;
(void)(ache_u_emit_element_address(ache_v_outside));
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 127LL)));
(void)(ache_u_emit_element_address(ache_v_outside));
(void)(ache_u_label_define(ache_v_outside));
(void)(ache_u_emit_prologue(2LL));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rcx));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rsi));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 8LL)));
(void)(ache_u_emit_mov_store_rbp(-8LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 8LL)));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_err_text("index out of bounds: "));
(void)(ache_u_emit_err_slot(-8LL));
(void)(ache_u_emit_err_text(" (len "));
(void)(ache_u_emit_err_slot(-16LL));
(void)(ache_u_emit_err_text(")\n"));
(void)(ache_u_emit_exit(1LL));
}
}
void ache_u_emit_element_address(__attribute__((unused)) int64_t ache_v_outside) {
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rdi, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_jcc(3LL, ache_v_outside));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rdi, 16LL));
(void)(ache_u_emit_lea_indexed(ache_v_rax, ache_v_rdx, ache_v_rsi, 3LL, 0LL));
(void)(ache_u_emit_ret());
}
void ache_u_emit_stderr_cstr(__attribute__((unused)) int64_t ache_v_slot) {
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_slot));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, ache_v_slot));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
}
void ache_u_native_arr() {
if ((ache_arr_get(ache_v_rt_used, 86LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 86LL)));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rdi, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_arr_get(ache_v_rt, 92LL)));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_mov_store_mem(ache_v_rdi, 0LL, ache_v_rcx));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdx, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_ret());
}
if ((ache_arr_get(ache_v_rt_used, 87LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 87LL)));
(void)(ache_u_emit_prologue(4LL));
(void)(ache_u_emit_spill_args(2LL));
int64_t ache_v_remove_oob = ache_u_label_new(); (void)ache_v_remove_oob;
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rdi, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_jcc(3LL, ache_v_remove_oob));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdx, ache_v_rsi, 3LL, 0LL));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_lea_indexed(ache_v_rdi, ache_v_rdx, ache_v_rsi, 3LL, 0LL));
(void)(ache_u_emit_lea_indexed(ache_v_rsi, ache_v_rdx, ache_v_rsi, 3LL, 8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rax, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_sub_rr(ache_v_rdx, ache_v_rcx));
(void)(ache_u_emit_dec_rr(ache_v_rdx));
(void)(ache_u_emit_imul_imm8(ache_v_rdx, ache_v_rdx, 8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rax, 0LL));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_mov_store_mem(ache_v_rax, 0LL, ache_v_rcx));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_remove_oob));
(void)(ache_u_emit_leave());
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_jmp(ache_arr_get(ache_v_rt, 93LL)));
}
if ((ache_arr_get(ache_v_rt_used, 88LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 88LL)));
(void)(ache_u_emit_prologue(4LL));
(void)(ache_u_emit_spill_args(3LL));
int64_t ache_v_insert_oob = ache_u_label_new(); (void)ache_v_insert_oob;
int64_t ache_v_insert_enough = ache_u_label_new(); (void)ache_v_insert_enough;
int64_t ache_v_insert_shift = ache_u_label_new(); (void)ache_v_insert_shift;
int64_t ache_v_insert_done = ache_u_label_new(); (void)ache_v_insert_done;
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rdi, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_jcc(7LL, ache_v_insert_oob));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rdi, 0LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rdi, 8LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(2LL, ache_v_insert_enough));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rcx, 16777216LL));
(void)(ache_u_emit_jcc(3LL, ache_u_trap("native runtime: array too large")));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_add_imm8(ache_v_rcx, 8LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rdi, 8LL, ache_v_rcx));
(void)(ache_u_emit_imul_imm8(ache_v_rdi, ache_v_rcx, 8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rsi, ache_v_rcx, 16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rcx, 0LL));
(void)(ache_u_emit_imul_imm8(ache_v_rdx, ache_v_rdx, 8LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 16LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_label_define(ache_v_insert_enough));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_insert_shift));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(6LL, ache_v_insert_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdx, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_store_indexed(ache_v_rdx, ache_v_rcx, 3LL, 0LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_insert_shift));
(void)(ache_u_label_define(ache_v_insert_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_mov_store_indexed(ache_v_rdx, ache_v_rcx, 3LL, 0LL, ache_v_rax));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rdi, 0LL));
(void)(ache_u_emit_inc_rr(ache_v_rcx));
(void)(ache_u_emit_mov_store_mem(ache_v_rdi, 0LL, ache_v_rcx));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_insert_oob));
(void)(ache_u_emit_leave());
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_jmp(ache_arr_get(ache_v_rt, 93LL)));
}
if ((ache_arr_get(ache_v_rt_used, 89LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 89LL)));
(void)(ache_u_emit_xor_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_mov_store_mem(ache_v_rdi, 0LL, ache_v_rcx));
(void)(ache_u_emit_ret());
}
if ((ache_arr_get(ache_v_rt_used, 90LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 90LL)));
int64_t ache_v_truncate_oob = ache_u_label_new(); (void)ache_v_truncate_oob;
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rdi, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_jcc(7LL, ache_v_truncate_oob));
(void)(ache_u_emit_mov_store_mem(ache_v_rdi, 0LL, ache_v_rsi));
(void)(ache_u_emit_ret());
(void)(ache_u_label_define(ache_v_truncate_oob));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_jmp(ache_arr_get(ache_v_rt, 94LL)));
}
if ((ache_arr_get(ache_v_rt_used, 91LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 91LL)));
int64_t ache_v_swap_oob_i = ache_u_label_new(); (void)ache_v_swap_oob_i;
int64_t ache_v_swap_oob_j = ache_u_label_new(); (void)ache_v_swap_oob_j;
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rdi, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_jcc(3LL, ache_v_swap_oob_i));
(void)(ache_u_emit_cmp_rr(ache_v_rdx, ache_v_rcx));
(void)(ache_u_emit_jcc(3LL, ache_v_swap_oob_j));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_r8, ache_v_rax, ache_v_rsi, 3LL, 0LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_r9, ache_v_rax, ache_v_rdx, 3LL, 0LL));
(void)(ache_u_emit_mov_store_indexed(ache_v_rax, ache_v_rsi, 3LL, 0LL, ache_v_r9));
(void)(ache_u_emit_mov_store_indexed(ache_v_rax, ache_v_rdx, 3LL, 0LL, ache_v_r8));
(void)(ache_u_emit_ret());
(void)(ache_u_label_define(ache_v_swap_oob_i));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_jmp(ache_arr_get(ache_v_rt, 93LL)));
(void)(ache_u_label_define(ache_v_swap_oob_j));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rdx));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_jmp(ache_arr_get(ache_v_rt, 93LL)));
}
if ((ache_arr_get(ache_v_rt_used, 92LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 92LL)));
const char* ache_v_pop_msg = "pop from empty array\n"; (void)ache_v_pop_msg;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_pop_msg); int64_t _a1 = ache_str_len(ache_v_pop_msg); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 93LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 93LL)));
const char* ache_v_index_msg = "index out of bounds: "; (void)ache_v_index_msg;
(void)(({ int64_t _a0 = ache_v_rdx; int64_t _a1 = ache_u_pool(ache_v_index_msg); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(({ int64_t _a0 = ache_v_rcx; int64_t _a1 = ache_str_len(ache_v_index_msg); ache_u_emit_mov_imm32(_a0, _a1); }));
(void)(ache_u_emit_jmp(ache_arr_get(ache_v_rt, 95LL)));
}
if ((ache_arr_get(ache_v_rt_used, 94LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 94LL)));
const char* ache_v_truncate_msg = "truncate out of bounds: "; (void)ache_v_truncate_msg;
(void)(({ int64_t _a0 = ache_v_rdx; int64_t _a1 = ache_u_pool(ache_v_truncate_msg); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(({ int64_t _a0 = ache_v_rcx; int64_t _a1 = ache_str_len(ache_v_truncate_msg); ache_u_emit_mov_imm32(_a0, _a1); }));
(void)(ache_u_emit_jmp(ache_arr_get(ache_v_rt, 95LL)));
}
if ((ache_arr_get(ache_v_rt_used, 95LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 95LL)));
(void)(ache_u_emit_prologue(6LL));
(void)(ache_u_emit_spill_args(4LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -32LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 8LL)));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_stderr_cstr(-40LL));
const char* ache_v_mid_msg = " (len "; (void)ache_v_mid_msg;
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool(ache_v_mid_msg); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(({ int64_t _a0 = ache_v_rdx; int64_t _a1 = ache_str_len(ache_v_mid_msg); ache_u_emit_mov_imm32(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 8LL)));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_stderr_cstr(-40LL));
const char* ache_v_end_msg = ")\n"; (void)ache_v_end_msg;
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool(ache_v_end_msg); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(({ int64_t _a0 = ache_v_rdx; int64_t _a1 = ache_str_len(ache_v_end_msg); ache_u_emit_mov_imm32(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 1LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 60LL));
(void)(ache_u_emit_syscall());
}
if ((ache_arr_get(ache_v_rt_used, 126LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 126LL)));
(void)(ache_u_emit_prologue(6LL));
(void)(ache_u_emit_spill_args(4LL));
int64_t ache_v_search_top = ache_u_label_new(); (void)ache_v_search_top;
int64_t ache_v_search_rev = ache_u_label_new(); (void)ache_v_search_rev;
int64_t ache_v_search_elem = ache_u_label_new(); (void)ache_v_search_elem;
int64_t ache_v_search_str = ache_u_label_new(); (void)ache_v_search_str;
int64_t ache_v_search_hit = ache_u_label_new(); (void)ache_v_search_hit;
int64_t ache_v_search_contains = ache_u_label_new(); (void)ache_v_search_contains;
int64_t ache_v_search_count = ache_u_label_new(); (void)ache_v_search_count;
int64_t ache_v_search_next = ache_u_label_new(); (void)ache_v_search_next;
int64_t ache_v_search_dec = ache_u_label_new(); (void)ache_v_search_dec;
int64_t ache_v_search_neg = ache_u_label_new(); (void)ache_v_search_neg;
int64_t ache_v_search_done = ache_u_label_new(); (void)ache_v_search_done;
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rcx, 1LL));
(void)(ache_u_emit_jcc(4LL, ache_v_search_neg));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rcx, 2LL));
(void)(ache_u_emit_jcc(5LL, ache_v_search_top));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_search_neg));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_search_top));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rcx, 2LL));
(void)(ache_u_emit_jcc(4LL, ache_v_search_rev));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_search_done));
(void)(ache_u_emit_jmp(ache_v_search_elem));
(void)(ache_u_label_define(ache_v_search_rev));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_search_done));
(void)(ache_u_label_define(ache_v_search_elem));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rdi, ache_v_rcx, ache_v_rax, 3LL, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_test_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_jcc(5LL, ache_v_search_str));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_cmp_rr(ache_v_rdi, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_search_hit));
(void)(ache_u_emit_jmp(ache_v_search_next));
(void)(ache_u_label_define(ache_v_search_str));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_search_next));
(void)(ache_u_label_define(ache_v_search_hit));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rcx, 3LL));
(void)(ache_u_emit_jcc(4LL, ache_v_search_count));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rcx, 0LL));
(void)(ache_u_emit_jcc(4LL, ache_v_search_contains));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_search_done));
(void)(ache_u_label_define(ache_v_search_contains));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_search_done));
(void)(ache_u_label_define(ache_v_search_count));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_search_next));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rcx, 2LL));
(void)(ache_u_emit_jcc(4LL, ache_v_search_dec));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_search_top));
(void)(ache_u_label_define(ache_v_search_dec));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_search_top));
(void)(ache_u_label_define(ache_v_search_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_epilogue());
}
}
void ache_u_emit_err_text(__attribute__((unused)) const char* ache_v_msg) {
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool(ache_v_msg); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(({ int64_t _a0 = ache_v_rdx; int64_t _a1 = ache_str_len(ache_v_msg); ache_u_emit_mov_imm32(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
}
void ache_u_emit_err_slot(__attribute__((unused)) int64_t ache_v_slot) {
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_slot));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, ache_v_slot));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
}
void ache_u_emit_exit(__attribute__((unused)) int64_t ache_v_status) {
(void)(ache_u_emit_mov_imm32(ache_v_rdi, ache_v_status));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 60LL));
(void)(ache_u_emit_syscall());
}
void ache_u_emit_err_escaped(__attribute__((unused)) int64_t ache_v_slot) {
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_mov_load_rbp(ache_v_rbx, ache_v_slot));
(void)(ache_u_emit_xor_rr(ache_v_r12, ache_v_r12));
int64_t ache_v_loop = ache_u_label_new(); (void)ache_v_loop;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
int64_t ache_v_escape = ache_u_label_new(); (void)ache_v_escape;
int64_t ache_v_next = ache_u_label_new(); (void)ache_v_next;
(void)(ache_u_label_define(ache_v_loop));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rbx));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_r12));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rcx, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_done));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, 32LL));
(void)(ache_u_emit_jcc(2LL, ache_v_escape));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, 127LL));
(void)(ache_u_emit_jcc(4LL, ache_v_escape));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_add_rr(ache_v_rsi, ache_v_r12));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 1LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_jmp(ache_v_next));
(void)(ache_u_label_define(ache_v_escape));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rax));
(void)(ache_u_emit_err_text("\\x"));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r13));
(void)(ache_u_emit_shift_imm8(5LL, ache_v_rax, 4LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("0123456789abcdef"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_add_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 1LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r13));
(void)(ache_u_emit_alu_imm32(4LL, ache_v_rax, 15LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("0123456789abcdef"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_add_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 1LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_label_define(ache_v_next));
(void)(ache_u_emit_inc_rr(ache_v_r12));
(void)(ache_u_emit_jmp(ache_v_loop));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
}
void ache_u_emit_exit_naming(__attribute__((unused)) const char* ache_v_msg, __attribute__((unused)) int64_t ache_v_slot, __attribute__((unused)) int64_t ache_v_status) {
(void)(ache_u_emit_err_text(ache_v_msg));
(void)(ache_u_emit_err_escaped(ache_v_slot));
(void)(ache_u_emit_err_text("\n"));
(void)(ache_u_emit_exit(ache_v_status));
}
void ache_u_native_io() {
if ((ache_arr_get(ache_v_rt_used, 21LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 21LL)));
(void)(ache_u_emit_prologue(7LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rdi));
int64_t ache_v_cannot_open = ache_u_label_new(); (void)ache_v_cannot_open;
int64_t ache_v_cannot_read = ache_u_label_new(); (void)ache_v_cannot_read;
int64_t ache_v_nul_byte = ache_u_label_new(); (void)ache_v_nul_byte;
int64_t ache_v_use_stdin = ache_u_label_new(); (void)ache_v_use_stdin;
int64_t ache_v_have_fd = ache_u_label_new(); (void)ache_v_have_fd;
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("/dev/stdout"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_cannot_open));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -40LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("/dev/stderr"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_cannot_open));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -40LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("/dev/stdin"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_use_stdin));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -40LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 2LL));
(void)(ache_u_emit_mov_imm32(ache_v_rsi, 0LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_cannot_open));
(void)(ache_u_emit_mov_store_rbp(-8LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_have_fd));
(void)(ache_u_label_define(ache_v_use_stdin));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-8LL, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_have_fd));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 8192LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 8192LL));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_rd = ache_u_label_new(); (void)ache_v_rd;
int64_t ache_v_room = ache_u_label_new(); (void)ache_v_room;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_label_define(ache_v_rd));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_alu_imm32(0LL, ache_v_rcx, 4097LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_cmp_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_room));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-56LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -24LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -56LL));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_rd));
(void)(ache_u_label_define(ache_v_room));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_add_rr(ache_v_rsi, ache_v_rcx));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 4096LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_cmp_imm8(ache_v_rax, -4LL));
(void)(ache_u_emit_jcc(4LL, ache_v_rd));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_cannot_read));
(void)(ache_u_emit_jcc(4LL, ache_v_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rcx));
(void)(ache_u_emit_jmp(ache_v_rd));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_keep_open = ache_u_label_new(); (void)ache_v_keep_open;
(void)(ache_u_emit_jcc(4LL, ache_v_keep_open));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 3LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_label_define(ache_v_keep_open));
int64_t ache_v_scan = ache_u_label_new(); (void)ache_v_scan;
int64_t ache_v_scanned = ache_u_label_new(); (void)ache_v_scanned;
(void)(ache_u_emit_xor_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_label_define(ache_v_scan));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -24LL));
(void)(ache_u_emit_cmp_rr(ache_v_rcx, ache_v_rdx));
(void)(ache_u_emit_jcc(3LL, ache_v_scanned));
(void)(ache_u_emit_mov_load_rbp(ache_v_r8, -16LL));
(void)(ache_u_emit_add_rr(ache_v_r8, ache_v_rcx));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_r8, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_nul_byte));
(void)(ache_u_emit_inc_rr(ache_v_rcx));
(void)(ache_u_emit_jmp(ache_v_scan));
(void)(ache_u_label_define(ache_v_scanned));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 32LL; ache_u_emit_mov_store_rip_add(_a0, _a1, _a2); }));
(void)(({ int64_t _a0 = ache_v_rcx; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 40LL; ache_u_emit_mov_store_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_cannot_open));
(void)(ache_u_emit_exit_naming("cannot open ", -40LL, 2LL));
(void)(ache_u_label_define(ache_v_cannot_read));
(void)(ache_u_emit_exit_naming("cannot read ", -40LL, 2LL));
(void)(ache_u_label_define(ache_v_nul_byte));
(void)(ache_u_emit_exit_naming("error: NUL byte in ", -40LL, 1LL));
}
if ((ache_arr_get(ache_v_rt_used, 22LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 22LL)));
(void)(ache_u_emit_prologue(5LL));
(void)(ache_u_emit_mov_store_rbp(-8LL, ache_v_rsi));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rdi));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rsi, 0LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rcx, 16LL));
(void)(ache_u_emit_xor_rr(ache_v_rcx, ache_v_rcx));
int64_t ache_v_convert = ache_u_label_new(); (void)ache_v_convert;
int64_t ache_v_converted = ache_u_label_new(); (void)ache_v_converted;
int64_t ache_v_open_fail = ache_u_label_new(); (void)ache_v_open_fail;
int64_t ache_v_write_fail = ache_u_label_new(); (void)ache_v_write_fail;
(void)(ache_u_label_define(ache_v_convert));
(void)(ache_u_emit_cmp_rr(ache_v_rcx, ache_v_rdx));
(void)(ache_u_emit_jcc(3LL, ache_v_converted));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, 255LL));
(void)(ache_u_emit_jcc(7LL, ache_u_trap("write_bytes: byte out of range")));
(void)(ache_u_emit_mov_rr(ache_v_r8, ache_v_rsi));
(void)(ache_u_emit_add_rr(ache_v_r8, ache_v_rcx));
(void)(ache_u_emit_mov_byte_mem_reg(ache_v_r8, ache_v_rax));
(void)(ache_u_emit_inc_rr(ache_v_rcx));
(void)(ache_u_emit_jmp(ache_v_convert));
(void)(ache_u_label_define(ache_v_converted));
int64_t ache_v_std_out = ache_u_label_new(); (void)ache_v_std_out;
int64_t ache_v_std_err = ache_u_label_new(); (void)ache_v_std_err;
int64_t ache_v_do_write = ache_u_label_new(); (void)ache_v_do_write;
int64_t ache_v_done_true = ache_u_label_new(); (void)ache_v_done_true;
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("/dev/stdin"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_open_fail));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("/dev/stdout"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_std_out));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("/dev/stderr"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_std_err));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_mov_imm32(ache_v_rsi, 193LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 384LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 2LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_open_fail));
(void)(ache_u_emit_jmp(ache_v_do_write));
(void)(ache_u_label_define(ache_v_std_out));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_jmp(ache_v_do_write));
(void)(ache_u_label_define(ache_v_std_err));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 2LL));
(void)(ache_u_label_define(ache_v_do_write));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rcx, 0LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_write_fail));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_done_true));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 3LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_write_fail));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_write_fail));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_open_fail));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 3LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 87LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_label_define(ache_v_open_fail));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_done_true));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 23LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 23LL)));
(void)(ache_u_emit_fs_op(3LL));
}
if ((ache_arr_get(ache_v_rt_used, 36LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 36LL)));
(void)(ache_u_emit_stat_probe(0LL));
}
if ((ache_arr_get(ache_v_rt_used, 37LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 37LL)));
(void)(ache_u_emit_stat_probe(2LL));
}
if ((ache_arr_get(ache_v_rt_used, 38LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 38LL)));
(void)(ache_u_emit_stat_probe(3LL));
}
if ((ache_arr_get(ache_v_rt_used, 39LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 39LL)));
(void)(ache_u_emit_fs_op(1LL));
}
if ((ache_arr_get(ache_v_rt_used, 40LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 40LL)));
(void)(ache_u_emit_fs_op(2LL));
}
if ((ache_arr_get(ache_v_rt_used, 41LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 41LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rsi, 4LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 21LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
(void)(ache_u_emit_ret());
}
if ((ache_arr_get(ache_v_rt_used, 140LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 140LL)));
(void)(ache_u_emit_prologue(7LL));
(void)(ache_u_emit_spill_args(1LL));
int64_t ache_v_rb_unopened = ache_u_label_new(); (void)ache_v_rb_unopened;
int64_t ache_v_rb_unreadable = ache_u_label_new(); (void)ache_v_rb_unreadable;
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_mov_store_rbp(-56LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("/dev/stdout"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_rb_unopened));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("/dev/stderr"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_rb_unopened));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("/dev/stdin"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_rb_open = ache_u_label_new(); (void)ache_v_rb_open;
(void)(ache_u_emit_jcc(5LL, ache_v_rb_open));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-56LL, ache_v_rax));
int64_t ache_v_rb_ready = ache_u_label_new(); (void)ache_v_rb_ready;
(void)(ache_u_emit_jmp(ache_v_rb_ready));
(void)(ache_u_label_define(ache_v_rb_open));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_xor_rr(ache_v_rsi, ache_v_rsi));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 2LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_rb_unopened));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_rb_ready));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 18LL)));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 4096LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_rb_read = ache_u_label_new(); (void)ache_v_rb_read;
int64_t ache_v_rb_done = ache_u_label_new(); (void)ache_v_rb_done;
(void)(ache_u_label_define(ache_v_rb_read));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -32LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 4096LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_cmp_imm8(ache_v_rax, -4LL));
(void)(ache_u_emit_jcc(4LL, ache_v_rb_read));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_rb_unreadable));
(void)(ache_u_emit_jcc(4LL, ache_v_rb_done));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
int64_t ache_v_rb_push = ache_u_label_new(); (void)ache_v_rb_push;
int64_t ache_v_rb_pushed = ache_u_label_new(); (void)ache_v_rb_pushed;
(void)(ache_u_label_define(ache_v_rb_push));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_rb_pushed));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rsi, ache_v_rcx, ache_v_rax, 0LL, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 19LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_rb_push));
(void)(ache_u_label_define(ache_v_rb_pushed));
(void)(ache_u_emit_jmp(ache_v_rb_read));
(void)(ache_u_label_define(ache_v_rb_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -56LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_rb_ret = ache_u_label_new(); (void)ache_v_rb_ret;
(void)(ache_u_emit_jcc(4LL, ache_v_rb_ret));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 3LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_label_define(ache_v_rb_ret));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_rb_unopened));
(void)(ache_u_emit_exit_naming("cannot open ", -8LL, 2LL));
(void)(ache_u_label_define(ache_v_rb_unreadable));
(void)(ache_u_emit_exit_naming("cannot read ", -8LL, 2LL));
}
if ((ache_arr_get(ache_v_rt_used, 141LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 141LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 84LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
(void)(ache_u_emit_ret());
}
if ((ache_arr_get(ache_v_rt_used, 130LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 130LL)));
(void)(ache_u_emit_prologue(24LL));
(void)(ache_u_emit_spill_args(1LL));
int64_t ache_v_ma_false = ache_u_label_new(); (void)ache_v_ma_false;
int64_t ache_v_ma_true = ache_u_label_new(); (void)ache_v_ma_true;
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rdi, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_ma_false));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_inc_rr(ache_v_rdi));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -24LL));
(void)(ache_u_emit_inc_rr(ache_v_rdx));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
int64_t ache_v_ma_strip = ache_u_label_new(); (void)ache_v_ma_strip;
int64_t ache_v_ma_stripped = ache_u_label_new(); (void)ache_v_ma_stripped;
(void)(ache_u_label_define(ache_v_ma_strip));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 1LL));
(void)(ache_u_emit_jcc(14LL, ache_v_ma_stripped));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 47LL));
(void)(ache_u_emit_jcc(5LL, ache_v_ma_stripped));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rdi, 0LL));
(void)(ache_u_emit_jmp(ache_v_ma_strip));
(void)(ache_u_label_define(ache_v_ma_stripped));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_ma_loop = ache_u_label_new(); (void)ache_v_ma_loop;
int64_t ache_v_ma_next = ache_u_label_new(); (void)ache_v_ma_next;
int64_t ache_v_ma_component = ache_u_label_new(); (void)ache_v_ma_component;
(void)(ache_u_label_define(ache_v_ma_loop));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(15LL, ache_v_ma_true));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 47LL));
(void)(ache_u_emit_jcc(4LL, ache_v_ma_component));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_ma_component));
(void)(ache_u_emit_jmp(ache_v_ma_next));
(void)(ache_u_label_define(ache_v_ma_component));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rcx));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rdi, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_lea_mem(ache_v_rsi, ache_v_rbp, -184LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 4LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_ma_mkdir = ache_u_label_new(); (void)ache_v_ma_mkdir;
int64_t ache_v_ma_restore = ache_u_label_new(); (void)ache_v_ma_restore;
(void)(ache_u_emit_jcc(5LL, ache_v_ma_mkdir));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rbp, -160LL));
(void)(ache_u_emit_alu_imm32(4LL, ache_v_rax, 0xF000LL));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, 0x4000LL));
(void)(ache_u_emit_jcc(5LL, ache_v_ma_false));
(void)(ache_u_emit_jmp(ache_v_ma_restore));
(void)(ache_u_label_define(ache_v_ma_mkdir));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_imm32(ache_v_rsi, 511LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 83LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_ma_restore));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_lea_mem(ache_v_rsi, ache_v_rbp, -184LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 4LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_ma_false));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rbp, -160LL));
(void)(ache_u_emit_alu_imm32(4LL, ache_v_rax, 0xF000LL));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, 0x4000LL));
(void)(ache_u_emit_jcc(5LL, ache_v_ma_false));
(void)(ache_u_label_define(ache_v_ma_restore));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rcx));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_mov_byte_mem_reg(ache_v_rdi, ache_v_rax));
(void)(ache_u_label_define(ache_v_ma_next));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_ma_loop));
(void)(ache_u_label_define(ache_v_ma_true));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_ma_false));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 131LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 131LL)));
(void)(ache_u_emit_prologue(28LL));
(void)(ache_u_emit_spill_args(2LL));
int64_t ache_v_cf_false = ache_u_label_new(); (void)ache_v_cf_false;
AcheArray* ache_v_cf_names = ache_arr_of(3, (int64_t)(uintptr_t)("/dev/stdin"), (int64_t)(uintptr_t)("/dev/stdout"), (int64_t)(uintptr_t)("/dev/stderr")); (void)ache_v_cf_names;
int64_t ache_v_cf_i = 0LL; (void)ache_v_cf_i;
while ((ache_v_cf_i < 3LL)) {
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool(((const char*)(uintptr_t)ache_arr_get(ache_v_cf_names, ache_v_cf_i))); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_cf_false));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool(((const char*)(uintptr_t)ache_arr_get(ache_v_cf_names, ache_v_cf_i))); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_cf_false));
(void)(({ int64_t _v = ache_v_cf_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_cf_i = _v; _v; }));
}
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_lea_mem(ache_v_rsi, ache_v_rbp, -224LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 4LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_cf_false));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rbp, -200LL));
(void)(ache_u_emit_alu_imm32(4LL, ache_v_rax, 0xF000LL));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, 0x8000LL));
(void)(ache_u_emit_jcc(5LL, ache_v_cf_false));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rbp, -224LL));
(void)(ache_u_emit_mov_store_rbp(-64LL, ache_v_rax));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rbp, -216LL));
(void)(ache_u_emit_mov_store_rbp(-72LL, ache_v_rax));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rbp, -200LL));
(void)(ache_u_emit_alu_imm32(4LL, ache_v_rax, 511LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_lea_mem(ache_v_rsi, ache_v_rbp, -224LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 4LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_cf_open_in = ache_u_label_new(); (void)ache_v_cf_open_in;
(void)(ache_u_emit_jcc(5LL, ache_v_cf_open_in));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rbp, -200LL));
(void)(ache_u_emit_alu_imm32(4LL, ache_v_rax, 0xF000LL));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, 0x8000LL));
(void)(ache_u_emit_jcc(5LL, ache_v_cf_false));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rbp, -224LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -64LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
int64_t ache_v_cf_existed = ache_u_label_new(); (void)ache_v_cf_existed;
(void)(ache_u_emit_jcc(5LL, ache_v_cf_existed));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rbp, -216LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -72LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_cf_false));
(void)(ache_u_label_define(ache_v_cf_existed));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_cf_open_in));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_xor_rr(ache_v_rsi, ache_v_rsi));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 2LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_cf_false));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
int64_t ache_v_cf_close_in_false = ache_u_label_new(); (void)ache_v_cf_close_in_false;
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_cf_excl = ache_u_label_new(); (void)ache_v_cf_excl;
int64_t ache_v_cf_open_out = ache_u_label_new(); (void)ache_v_cf_open_out;
(void)(ache_u_emit_jcc(4LL, ache_v_cf_excl));
(void)(ache_u_emit_mov_imm32(ache_v_rsi, 577LL));
(void)(ache_u_emit_jmp(ache_v_cf_open_out));
(void)(ache_u_label_define(ache_v_cf_excl));
(void)(ache_u_emit_mov_imm32(ache_v_rsi, 193LL));
(void)(ache_u_label_define(ache_v_cf_open_out));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -40LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 2LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_cf_have_out = ache_u_label_new(); (void)ache_v_cf_have_out;
(void)(ache_u_emit_jcc(13LL, ache_v_cf_have_out));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -48LL));
(void)(ache_u_emit_test_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_jcc(5LL, ache_v_cf_close_in_false));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, -17LL));
(void)(ache_u_emit_jcc(5LL, ache_v_cf_close_in_false));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_imm32(ache_v_rsi, 577LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -40LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 2LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_cf_close_in_false));
(void)(ache_u_label_define(ache_v_cf_have_out));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_cf_copy = ache_u_label_new(); (void)ache_v_cf_copy;
int64_t ache_v_cf_close_both_false = ache_u_label_new(); (void)ache_v_cf_close_both_false;
(void)(ache_u_emit_jcc(5LL, ache_v_cf_copy));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -40LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 91LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_cf_close_both_false));
(void)(ache_u_label_define(ache_v_cf_copy));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 16384LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-56LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_mov_store_rbp(-80LL, ache_v_rax));
int64_t ache_v_cf_read = ache_u_label_new(); (void)ache_v_cf_read;
int64_t ache_v_cf_finish = ache_u_label_new(); (void)ache_v_cf_finish;
(void)(ache_u_label_define(ache_v_cf_read));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -56LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 16384LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_cmp_imm8(ache_v_rax, -4LL));
(void)(ache_u_emit_jcc(4LL, ache_v_cf_read));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_cf_bad = ache_u_label_new(); (void)ache_v_cf_bad;
(void)(ache_u_emit_jcc(12LL, ache_v_cf_bad));
(void)(ache_u_emit_jcc(4LL, ache_v_cf_finish));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -56LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_cf_read));
(void)(ache_u_label_define(ache_v_cf_bad));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-80LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_cf_finish));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 3LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_cf_close_out = ache_u_label_new(); (void)ache_v_cf_close_out;
(void)(ache_u_emit_jcc(4LL, ache_v_cf_close_out));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-80LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_cf_close_out));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -32LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 3LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_cf_done = ache_u_label_new(); (void)ache_v_cf_done;
(void)(ache_u_emit_jcc(4LL, ache_v_cf_done));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-80LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_cf_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -80LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_cf_close_both_false));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -32LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 3LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_label_define(ache_v_cf_close_in_false));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 3LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_label_define(ache_v_cf_false));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 24LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 24LL)));
(void)(ache_u_emit_prologue(2LL));
(void)(ache_u_emit_spill_args(2LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_u_trap("native runtime: write failed")));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("\n"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 1LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_u_trap("native runtime: write failed")));
(void)(ache_u_emit_epilogue());
}
}
void ache_u_emit_xorshift33() {
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_shift_imm8(5LL, ache_v_rcx, 33LL));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rcx));
}
void ache_u_emit_map_lookup(__attribute__((unused)) int64_t ache_v_miss) {
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 27LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 8LL));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
int64_t ache_v_probe = ache_u_label_new(); (void)ache_v_probe;
int64_t ache_v_found = ache_u_label_new(); (void)ache_v_found;
(void)(ache_u_label_define(ache_v_probe));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_miss));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_found));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 8LL));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_probe));
(void)(ache_u_label_define(ache_v_found));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
}
void ache_u_emit_elem_swap(__attribute__((unused)) int64_t ache_v_arr, __attribute__((unused)) int64_t ache_v_i, __attribute__((unused)) int64_t ache_v_j) {
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, ache_v_arr));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_i));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_j));
(void)(ache_u_emit_mov_load_indexed(ache_v_rsi, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_mov_store_indexed(ache_v_rdi, ache_v_rcx, 3LL, 0LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, ache_v_i));
(void)(ache_u_emit_mov_store_indexed(ache_v_rdi, ache_v_rcx, 3LL, 0LL, ache_v_rsi));
}
void ache_u_emit_sift_down() {
int64_t ache_v_loop_top = ache_u_label_new(); (void)ache_v_loop_top;
int64_t ache_v_chosen = ache_u_label_new(); (void)ache_v_chosen;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_label_define(ache_v_loop_top));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_done));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_chosen));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -48LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rdi, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rsi, ache_v_rsi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -48LL));
(void)(ache_u_emit_inc_rr(ache_v_rcx));
(void)(ache_u_emit_mov_load_indexed(ache_v_rsi, ache_v_rsi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(13LL, ache_v_chosen));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_chosen));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rdi, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rsi, ache_v_rsi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -48LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rsi, ache_v_rsi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(13LL, ache_v_done));
(void)(ache_u_emit_elem_swap(-16LL, -32LL, -48LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_loop_top));
(void)(ache_u_label_define(ache_v_done));
}
void ache_u_native_maps() {
if ((ache_arr_get(ache_v_rt_used, 27LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 27LL)));
(void)(ache_u_emit_prologue(6LL));
(void)(ache_u_emit_mov_store_rbp(-8LL, ache_v_rdi));
int64_t ache_v_have_seed = ache_u_label_new(); (void)ache_v_have_seed;
int64_t ache_v_set_ready = ache_u_label_new(); (void)ache_v_set_ready;
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 56LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_have_seed));
int64_t ache_v_retry = ache_u_label_new(); (void)ache_v_retry;
(void)(ache_u_label_define(ache_v_retry));
(void)(({ int64_t _a0 = ache_v_rdi; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 48LL; ache_u_emit_lea_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_mov_imm32(ache_v_rsi, 8LL));
(void)(ache_u_emit_xor_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 318LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_cmp_imm8(ache_v_rax, -4LL));
(void)(ache_u_emit_jcc(4LL, ache_v_retry));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 8LL));
(void)(ache_u_emit_jcc(4LL, ache_v_set_ready));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 16LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_imul_imm8(ache_v_rax, ache_v_rax, 8LL));
(void)(({ int64_t _a0 = ache_v_rcx; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 24LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_env_scan = ache_u_label_new(); (void)ache_v_env_scan;
int64_t ache_v_aux_start = ache_u_label_new(); (void)ache_v_aux_start;
int64_t ache_v_aux_scan = ache_u_label_new(); (void)ache_v_aux_scan;
int64_t ache_v_found_random = ache_u_label_new(); (void)ache_v_found_random;
int64_t ache_v_fallback = ache_u_label_new(); (void)ache_v_fallback;
(void)(ache_u_label_define(ache_v_env_scan));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rcx, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_aux_start));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_add_imm8(ache_v_rax, 8LL));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_env_scan));
(void)(ache_u_label_define(ache_v_aux_start));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_add_imm8(ache_v_rax, 8LL));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_aux_scan));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rcx, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_fallback));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 25LL));
(void)(ache_u_emit_jcc(4LL, ache_v_found_random));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_add_imm8(ache_v_rax, 16LL));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_aux_scan));
(void)(ache_u_label_define(ache_v_found_random));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rcx, 8LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_fallback));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rax, 0LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdx, ache_v_rax, 8LL));
(void)(ache_u_emit_xor_rr(ache_v_rcx, ache_v_rdx));
(void)(({ int64_t _a0 = ache_v_rcx; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 48LL; ache_u_emit_mov_store_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_jmp(ache_v_set_ready));
(void)(ache_u_label_define(ache_v_fallback));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 1LL));
(void)(ache_u_emit_lea_rbp(ache_v_rsi, -24LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 228LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_have_clock = ache_u_label_new(); (void)ache_v_have_clock;
(void)(ache_u_emit_jcc(4LL, ache_v_have_clock));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_have_clock));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 39LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_shift_imm8(4LL, ache_v_rcx, 32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_mov_imm64(ache_v_rdx, 0x7f4a7c15LL, 0x9e3779b9LL));
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_rdx));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_lea_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rcx));
(void)(({ int64_t _a0 = ache_v_rcx; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 24LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rcx));
(void)(({ int64_t _a0 = ache_v_rcx; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 0LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_xorshift33());
(void)(ache_u_emit_mov_imm64(ache_v_rcx, 0xed558ccdLL, 0xff51afd7LL));
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_xorshift33());
(void)(ache_u_emit_mov_imm64(ache_v_rcx, 0x1a85ec53LL, 0xc4ceb9feLL));
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_xorshift33());
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 48LL; ache_u_emit_mov_store_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_label_define(ache_v_set_ready));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 56LL; ache_u_emit_mov_store_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_label_define(ache_v_have_seed));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_imm64(ache_v_rax, 0x84222325LL, 0xcbf29ce4LL));
(void)(({ int64_t _a0 = ache_v_rcx; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 48LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_imm64(ache_v_rdx, 0x1b3LL, 0x100LL));
int64_t ache_v_scan = ache_u_label_new(); (void)ache_v_scan;
int64_t ache_v_fin = ache_u_label_new(); (void)ache_v_fin;
(void)(ache_u_label_define(ache_v_scan));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rcx, ache_v_rdi, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_fin));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_rdx));
(void)(ache_u_emit_inc_rr(ache_v_rdi));
(void)(ache_u_emit_jmp(ache_v_scan));
(void)(ache_u_label_define(ache_v_fin));
(void)(ache_u_emit_xorshift33());
(void)(ache_u_emit_mov_imm64(ache_v_rcx, 0xed558ccdLL, 0xff51afd7LL));
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_xorshift33());
(void)(ache_u_emit_mov_imm64(ache_v_rcx, 0x1a85ec53LL, 0xc4ceb9feLL));
(void)(ache_u_emit_imul_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_xorshift33());
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 28LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 28LL)));
(void)(ache_u_emit_prologue(2LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 32LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-8LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_mov_store_mem(ache_v_rax, 0LL, ache_v_rcx));
(void)(ache_u_emit_mov_imm32(ache_v_rcx, 16LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rax, 8LL, ache_v_rcx));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 128LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 16LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 128LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 24LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 29LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 29LL)));
(void)(ache_u_emit_prologue(10LL));
(void)(ache_u_emit_spill_args(3LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 27LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 8LL));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_probe = ache_u_label_new(); (void)ache_v_probe;
int64_t ache_v_probe_step = ache_u_label_new(); (void)ache_v_probe_step;
int64_t ache_v_empty = ache_u_label_new(); (void)ache_v_empty;
int64_t ache_v_add_key = ache_u_label_new(); (void)ache_v_add_key;
(void)(ache_u_label_define(ache_v_probe));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_empty));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_probe_step));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -24LL));
(void)(ache_u_emit_mov_store_indexed(ache_v_rdi, ache_v_rcx, 3LL, 0LL, ache_v_rsi));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_probe_step));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 8LL));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_probe));
(void)(ache_u_label_define(ache_v_empty));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_imul_imm8(ache_v_rax, ache_v_rax, 10LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 8LL));
(void)(ache_u_emit_imul_imm8(ache_v_rcx, ache_v_rcx, 7LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(14LL, ache_v_add_key));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 8LL));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rcx, 16777216LL));
(void)(ache_u_emit_jcc(3LL, ache_u_trap("native runtime: map too large")));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rcx));
(void)(ache_u_emit_imul_imm8(ache_v_rdi, ache_v_rcx, 8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-56LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -40LL));
(void)(ache_u_emit_imul_imm8(ache_v_rdi, ache_v_rdi, 8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-64LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
int64_t ache_v_rehash = ache_u_label_new(); (void)ache_v_rehash;
int64_t ache_v_rehashed = ache_u_label_new(); (void)ache_v_rehashed;
int64_t ache_v_next_old = ache_u_label_new(); (void)ache_v_next_old;
int64_t ache_v_place = ache_u_label_new(); (void)ache_v_place;
int64_t ache_v_placed = ache_u_label_new(); (void)ache_v_placed;
(void)(ache_u_label_define(ache_v_rehash));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 8LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_rehashed));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -48LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_next_old));
(void)(ache_u_emit_mov_store_rbp(-72LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -48LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_mov_store_rbp(-80LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -72LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 27LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_place));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -56LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_placed));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_place));
(void)(ache_u_label_define(ache_v_placed));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -56LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -72LL));
(void)(ache_u_emit_mov_store_indexed(ache_v_rdi, ache_v_rcx, 3LL, 0LL, ache_v_rsi));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -64LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -80LL));
(void)(ache_u_emit_mov_store_indexed(ache_v_rdi, ache_v_rcx, 3LL, 0LL, ache_v_rsi));
(void)(ache_u_emit_jmp(ache_v_next_old));
(void)(ache_u_label_define(ache_v_next_old));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_rehash));
(void)(ache_u_label_define(ache_v_rehashed));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rdi, 8LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -56LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rdi, 16LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -64LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rdi, 24LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 27LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 8LL));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_seek = ache_u_label_new(); (void)ache_v_seek;
(void)(ache_u_label_define(ache_v_seek));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_add_key));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 8LL));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_seek));
(void)(ache_u_label_define(ache_v_add_key));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_mov_store_indexed(ache_v_rdi, ache_v_rcx, 3LL, 0LL, ache_v_rsi));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -24LL));
(void)(ache_u_emit_mov_store_indexed(ache_v_rdi, ache_v_rcx, 3LL, 0LL, ache_v_rsi));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rdi, 0LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_mem(ache_v_rdi, 0LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 30LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 30LL)));
(void)(ache_u_emit_prologue(4LL));
(void)(ache_u_emit_spill_args(2LL));
int64_t ache_v_miss = ache_u_label_new(); (void)ache_v_miss;
(void)(ache_u_emit_map_lookup(ache_v_miss));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 24LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_miss));
(void)(ache_u_emit_exit_naming("key not found: ", -16LL, 1LL));
}
if ((ache_arr_get(ache_v_rt_used, 31LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 31LL)));
(void)(ache_u_emit_prologue(4LL));
(void)(ache_u_emit_spill_args(2LL));
int64_t ache_v_absent = ache_u_label_new(); (void)ache_v_absent;
(void)(ache_u_emit_map_lookup(ache_v_absent));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_absent));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 149LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 149LL)));
(void)(ache_u_emit_prologue(6LL));
(void)(ache_u_emit_spill_args(2LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 8LL));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rcx));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 27LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
int64_t ache_v_rm_probe = ache_u_label_new(); (void)ache_v_rm_probe;
int64_t ache_v_rm_absent = ache_u_label_new(); (void)ache_v_rm_absent;
int64_t ache_v_rm_found = ache_u_label_new(); (void)ache_v_rm_found;
int64_t ache_v_rm_outer = ache_u_label_new(); (void)ache_v_rm_outer;
int64_t ache_v_rm_inner = ache_u_label_new(); (void)ache_v_rm_inner;
int64_t ache_v_rm_move = ache_u_label_new(); (void)ache_v_rm_move;
int64_t ache_v_rm_done = ache_u_label_new(); (void)ache_v_rm_done;
(void)(ache_u_label_define(ache_v_rm_probe));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_rm_absent));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_rm_found));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_rm_probe));
(void)(ache_u_label_define(ache_v_rm_absent));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_rm_found));
(void)(ache_u_label_define(ache_v_rm_outer));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_xor_rr(ache_v_rsi, ache_v_rsi));
(void)(ache_u_emit_mov_store_indexed(ache_v_rdi, ache_v_rcx, 3LL, 0LL, ache_v_rsi));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 24LL));
(void)(ache_u_emit_mov_store_indexed(ache_v_rdi, ache_v_rcx, 3LL, 0LL, ache_v_rsi));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_rm_inner));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_rm_done));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 27LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_sub_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_and_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_rm_move));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -24LL));
(void)(ache_u_emit_sub_rr(ache_v_rcx, ache_v_rdx));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -40LL));
(void)(ache_u_emit_and_rr(ache_v_rcx, ache_v_rdx));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(7LL, ache_v_rm_move));
(void)(ache_u_emit_jmp(ache_v_rm_inner));
(void)(ache_u_label_define(ache_v_rm_move));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -48LL));
(void)(ache_u_emit_mov_store_indexed(ache_v_rdi, ache_v_rcx, 3LL, 0LL, ache_v_rsi));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_store_indexed(ache_v_rdi, ache_v_rcx, 3LL, 0LL, ache_v_rsi));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_rm_outer));
(void)(ache_u_label_define(ache_v_rm_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rdi, 0LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_mem(ache_v_rdi, 0LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 150LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 150LL)));
(void)(ache_u_emit_prologue(3LL));
(void)(ache_u_emit_spill_args(1LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -24LL));
(void)(ache_u_emit_inc_rr(ache_v_rdx));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rdi, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_add_imm8(ache_v_rcx, -97LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 25LL));
int64_t ache_v_cap_done = ache_u_label_new(); (void)ache_v_cap_done;
(void)(ache_u_emit_jcc(7LL, ache_v_cap_done));
(void)(ache_u_emit_add_imm8(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_byte_store_mem_reg(ache_v_rdi, 0LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_cap_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 128LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 128LL)));
(void)(ache_u_emit_prologue(4LL));
(void)(ache_u_emit_spill_args(3LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_miss_or = ache_u_label_new(); (void)ache_v_miss_or;
(void)(ache_u_emit_map_lookup(ache_v_miss_or));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 24LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_miss_or));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 32LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 32LL)));
(void)(ache_u_emit_prologue(6LL));
(void)(ache_u_emit_spill_args(1LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 18LL)));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
int64_t ache_v_collect = ache_u_label_new(); (void)ache_v_collect;
int64_t ache_v_collected = ache_u_label_new(); (void)ache_v_collected;
int64_t ache_v_skip = ache_u_label_new(); (void)ache_v_skip;
(void)(ache_u_label_define(ache_v_collect));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 8LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_collected));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_skip));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 19LL)));
(void)(ache_u_label_define(ache_v_skip));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_collect));
(void)(ache_u_label_define(ache_v_collected));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_shift_imm8(5LL, ache_v_rax, 1LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
int64_t ache_v_heapify = ache_u_label_new(); (void)ache_v_heapify;
int64_t ache_v_extract = ache_u_label_new(); (void)ache_v_extract;
int64_t ache_v_sorted = ache_u_label_new(); (void)ache_v_sorted;
(void)(ache_u_label_define(ache_v_heapify));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_extract));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_sift_down());
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_heapify));
(void)(ache_u_label_define(ache_v_extract));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
int64_t ache_v_extract_loop = ache_u_label_new(); (void)ache_v_extract_loop;
(void)(ache_u_label_define(ache_v_extract_loop));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 1LL));
(void)(ache_u_emit_jcc(12LL, ache_v_sorted));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_elem_swap(-16LL, -48LL, -24LL));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_sift_down());
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_extract_loop));
(void)(ache_u_label_define(ache_v_sorted));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 35LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 35LL)));
(void)(ache_u_emit_prologue(3LL));
(void)(ache_u_emit_spill_args(1LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 32LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 0LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rcx, 8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 8LL, ache_v_rax));
(void)(ache_u_emit_imul_imm8(ache_v_rax, ache_v_rax, 8LL));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 16LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rsi, ache_v_rcx, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -24LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 24LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rsi, ache_v_rcx, 24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -24LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_epilogue());
}
}
void ache_u_native_str1() {
if ((ache_arr_get(ache_v_rt_used, 42LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 42LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 43LL); int64_t _a1 = ache_arr_get(ache_v_rt, 44LL); bool _a2 = false; ache_u_emit_parse_int(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 43LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 43LL)));
const char* ache_v_msg = "parse_int: invalid integer\n"; (void)ache_v_msg;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg); int64_t _a1 = ache_str_len(ache_v_msg); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 44LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 44LL)));
const char* ache_v_msg2 = "parse_int: integer out of range\n"; (void)ache_v_msg2;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg2); int64_t _a1 = ache_str_len(ache_v_msg2); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 129LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 129LL)));
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rsi));
int64_t ache_v_parse_fail = ache_u_label_new(); (void)ache_v_parse_fail;
(void)(ache_u_emit_parse_int(ache_v_parse_fail, ache_v_parse_fail, true));
(void)(ache_u_label_define(ache_v_parse_fail));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_rbx));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
if ((ache_arr_get(ache_v_rt_used, 45LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 45LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 51LL); ache_u_emit_starts_with(_a0, _a1); }));
}
if ((ache_arr_get(ache_v_rt_used, 46LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 46LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 51LL); ache_u_emit_ends_with(_a0, _a1); }));
}
if ((ache_arr_get(ache_v_rt_used, 47LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 47LL)));
(void)(ache_u_emit_is_alpha());
}
if ((ache_arr_get(ache_v_rt_used, 48LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 48LL)));
(void)(ache_u_emit_is_space());
}
if ((ache_arr_get(ache_v_rt_used, 49LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 49LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); bool _a2 = true; ache_u_emit_case(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 50LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 50LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); bool _a2 = false; ache_u_emit_case(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 51LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 51LL)));
(void)(ache_u_emit_memcmp());
}
}
void ache_u_native_str2() {
if ((ache_arr_get(ache_v_rt_used, 52LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 52LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); ache_u_emit_last_index_of(_a0, _a1); }));
}
if ((ache_arr_get(ache_v_rt_used, 53LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 53LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 26LL); int64_t _a2 = ache_arr_get(ache_v_rt, 54LL); ache_u_emit_index_of_from(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 54LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 54LL)));
const char* ache_v_msg_from = "index_of_from out of bounds\n"; (void)ache_v_msg_from;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg_from); int64_t _a1 = ache_str_len(ache_v_msg_from); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 55LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 55LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); ache_u_emit_count(_a0, _a1); }));
}
if ((ache_arr_get(ache_v_rt_used, 56LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 56LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); int64_t _a2 = ache_arr_get(ache_v_rt, 3LL); int64_t _a3 = ache_arr_get(ache_v_rt, 57LL); int64_t _a4 = ache_u_pool(""); ache_u_emit_repeat(_a0, _a1, _a2, _a3, _a4); }));
}
if ((ache_arr_get(ache_v_rt_used, 57LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 57LL)));
const char* ache_v_msg_repeat = "repeat: result too large\n"; (void)ache_v_msg_repeat;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg_repeat); int64_t _a1 = ache_str_len(ache_v_msg_repeat); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 58LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 58LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); int64_t _a2 = ache_arr_get(ache_v_rt, 3LL); ache_u_emit_trim(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 59LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 59LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); int64_t _a2 = ache_arr_get(ache_v_rt, 3LL); ache_u_emit_trim_chars(_a0, _a1, _a2); }));
}
}
void ache_u_native_str3() {
const char* ache_v_msg = ""; (void)ache_v_msg;
if ((ache_arr_get(ache_v_rt_used, 62LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 62LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); int64_t _a2 = ache_arr_get(ache_v_rt, 3LL); int64_t _a3 = ache_arr_get(ache_v_rt, 63LL); int64_t _a4 = ache_arr_get(ache_v_rt, 64LL); bool _a5 = true; ache_u_emit_pad(_a0, _a1, _a2, _a3, _a4, _a5); }));
}
if ((ache_arr_get(ache_v_rt_used, 63LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 63LL)));
(void)((ache_v_msg = "pad_left: empty pad\n"));
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg); int64_t _a1 = ache_str_len(ache_v_msg); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 64LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 64LL)));
(void)((ache_v_msg = "pad_left: result too large\n"));
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg); int64_t _a1 = ache_str_len(ache_v_msg); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 65LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 65LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); int64_t _a2 = ache_arr_get(ache_v_rt, 3LL); int64_t _a3 = ache_arr_get(ache_v_rt, 66LL); int64_t _a4 = ache_arr_get(ache_v_rt, 67LL); bool _a5 = false; ache_u_emit_pad(_a0, _a1, _a2, _a3, _a4, _a5); }));
}
if ((ache_arr_get(ache_v_rt_used, 66LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 66LL)));
(void)((ache_v_msg = "pad_right: empty pad\n"));
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg); int64_t _a1 = ache_str_len(ache_v_msg); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 67LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 67LL)));
(void)((ache_v_msg = "pad_right: result too large\n"));
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg); int64_t _a1 = ache_str_len(ache_v_msg); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 68LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 68LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); int64_t _a2 = ache_arr_get(ache_v_rt, 3LL); int64_t _a3 = ache_arr_get(ache_v_rt, 69LL); ache_u_emit_replace(_a0, _a1, _a2, _a3); }));
}
if ((ache_arr_get(ache_v_rt_used, 69LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 69LL)));
(void)((ache_v_msg = "replace: result too large\n"));
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg); int64_t _a1 = ache_str_len(ache_v_msg); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 70LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 70LL)));
(void)(ache_u_emit_prologue(4LL));
(void)(ache_u_emit_spill_args(1LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 18LL)));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
int64_t ache_v_skip = ache_u_label_new(); (void)ache_v_skip;
int64_t ache_v_skip_adv = ache_u_label_new(); (void)ache_v_skip_adv;
int64_t ache_v_scan = ache_u_label_new(); (void)ache_v_scan;
int64_t ache_v_take = ache_u_label_new(); (void)ache_v_take;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_label_define(ache_v_skip));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rcx, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 32LL));
(void)(ache_u_emit_jcc(4LL, ache_v_skip_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 9LL));
(void)(ache_u_emit_jcc(4LL, ache_v_skip_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 10LL));
(void)(ache_u_emit_jcc(4LL, ache_v_skip_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 13LL));
(void)(ache_u_emit_jcc(5LL, ache_v_scan));
(void)(ache_u_label_define(ache_v_skip_adv));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_skip));
(void)(ache_u_label_define(ache_v_scan));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_scan_loop = ache_u_label_new(); (void)ache_v_scan_loop;
(void)(ache_u_label_define(ache_v_scan_loop));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rcx, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_take));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 32LL));
(void)(ache_u_emit_jcc(4LL, ache_v_take));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 9LL));
(void)(ache_u_emit_jcc(4LL, ache_v_take));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 10LL));
(void)(ache_u_emit_jcc(4LL, ache_v_take));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 13LL));
(void)(ache_u_emit_jcc(4LL, ache_v_take));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_scan_loop));
(void)(ache_u_label_define(ache_v_take));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_done));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_rcx));
(void)(ache_u_emit_sub_rr(ache_v_rdx, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rsi, ache_v_rsi));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 9LL)));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 19LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_skip));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_epilogue());
}
}
void ache_u_native_str4() {
if (((ache_arr_get(ache_v_rt_used, 132LL) == 1LL) || (ache_arr_get(ache_v_rt_used, 133LL) == 1LL))) {
int64_t ache_v_mode = 132LL; (void)ache_v_mode;
while ((ache_v_mode <= 133LL)) {
if ((ache_arr_get(ache_v_rt_used, ache_v_mode) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, ache_v_mode)));
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
if ((ache_v_mode == 132LL)) {
int64_t ache_v_lead = ache_u_label_new(); (void)ache_v_lead;
int64_t ache_v_lead_adv = ache_u_label_new(); (void)ache_v_lead_adv;
int64_t ache_v_measure = ache_u_label_new(); (void)ache_v_measure;
(void)(ache_u_label_define(ache_v_lead));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rcx, ache_v_rbx, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 32LL));
(void)(ache_u_emit_jcc(4LL, ache_v_lead_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 9LL));
(void)(ache_u_emit_jcc(4LL, ache_v_lead_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 10LL));
(void)(ache_u_emit_jcc(4LL, ache_v_lead_adv));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 13LL));
(void)(ache_u_emit_jcc(5LL, ache_v_measure));
(void)(ache_u_label_define(ache_v_lead_adv));
(void)(ache_u_emit_inc_rr(ache_v_rbx));
(void)(ache_u_emit_jmp(ache_v_lead));
(void)(ache_u_label_define(ache_v_measure));
}
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rax));
if ((ache_v_mode == 133LL)) {
int64_t ache_v_trail = ache_u_label_new(); (void)ache_v_trail;
int64_t ache_v_trail_dec = ache_u_label_new(); (void)ache_v_trail_dec;
int64_t ache_v_copy_label = ache_u_label_new(); (void)ache_v_copy_label;
(void)(ache_u_label_define(ache_v_trail));
(void)(ache_u_emit_test_rr(ache_v_r12, ache_v_r12));
(void)(ache_u_emit_jcc(4LL, ache_v_copy_label));
(void)(ache_u_emit_lea_indexed(ache_v_rcx, ache_v_rbx, ache_v_r12, 0LL, -1LL));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rcx, ache_v_rcx, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 32LL));
(void)(ache_u_emit_jcc(4LL, ache_v_trail_dec));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 9LL));
(void)(ache_u_emit_jcc(4LL, ache_v_trail_dec));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 10LL));
(void)(ache_u_emit_jcc(4LL, ache_v_trail_dec));
(void)(ache_u_emit_cmp_imm8(ache_v_rcx, 13LL));
(void)(ache_u_emit_jcc(5LL, ache_v_copy_label));
(void)(ache_u_label_define(ache_v_trail_dec));
(void)(ache_u_emit_dec_rr(ache_v_r12));
(void)(ache_u_emit_jmp(ache_v_trail));
(void)(ache_u_label_define(ache_v_copy_label));
}
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r12));
(void)(ache_u_emit_add_imm8(ache_v_rdi, 1LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r12));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_lea_indexed(ache_v_rcx, ache_v_r13, ache_v_r12, 0LL, 0LL));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rax, ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r13));
(void)(ache_u_emit_pop(ache_v_r12));
(void)(ache_u_emit_pop(ache_v_rbx));
(void)(ache_u_emit_ret());
}
(void)(({ int64_t _v = ache_v_mode; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_mode = _v; _v; }));
}
}
if (((ache_arr_get(ache_v_rt_used, 134LL) == 1LL) || (ache_arr_get(ache_v_rt_used, 135LL) == 1LL))) {
int64_t ache_v_mode = 134LL; (void)ache_v_mode;
while ((ache_v_mode <= 135LL)) {
if ((ache_arr_get(ache_v_rt_used, ache_v_mode) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, ache_v_mode)));
(void)(ache_u_emit_prologue(4LL));
(void)(ache_u_emit_spill_args(2LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_unchanged = ache_u_label_new(); (void)ache_v_unchanged;
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(7LL, ache_v_unchanged));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
if ((ache_v_mode == 135LL)) {
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_sub_rr(ache_v_rdi, ache_v_rax));
}
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -32LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 51LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_unchanged));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
if ((ache_v_mode == 134LL)) {
(void)(ache_u_emit_xor_rr(ache_v_rsi, ache_v_rsi));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -24LL));
}
else {
(void)(ache_u_emit_xor_rr(ache_v_rsi, ache_v_rsi));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_sub_rr(ache_v_rdx, ache_v_rax));
}
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 9LL)));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_unchanged));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_epilogue());
}
(void)(({ int64_t _v = ache_v_mode; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_mode = _v; _v; }));
}
}
if (((ache_arr_get(ache_v_rt_used, 136LL) == 1LL) || (ache_arr_get(ache_v_rt_used, 137LL) == 1LL))) {
int64_t ache_v_mode = 136LL; (void)ache_v_mode;
while ((ache_v_mode <= 137LL)) {
if ((ache_arr_get(ache_v_rt_used, ache_v_mode) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, ache_v_mode)));
(void)(ache_u_emit_prologue(5LL));
(void)(ache_u_emit_spill_args(2LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
if ((ache_v_mode == 136LL)) {
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 26LL)));
}
else {
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 52LL)));
}
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 18LL)));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_found = ache_u_label_new(); (void)ache_v_found;
(void)(ache_u_emit_jcc(13LL, ache_v_found));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 19LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_found));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_xor_rr(ache_v_rsi, ache_v_rsi));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -24LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 9LL)));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -32LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 19LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_add_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 9LL)));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -32LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 19LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_epilogue());
}
(void)(({ int64_t _v = ache_v_mode; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_mode = _v; _v; }));
}
}
if ((ache_arr_get(ache_v_rt_used, 138LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 138LL)));
(void)(ache_u_emit_prologue(4LL));
(void)(ache_u_emit_spill_args(1LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 18LL)));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
int64_t ache_v_top = ache_u_label_new(); (void)ache_v_top;
int64_t ache_v_scan = ache_u_label_new(); (void)ache_v_scan;
int64_t ache_v_take = ache_u_label_new(); (void)ache_v_take;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_label_define(ache_v_top));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rcx, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_scan));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rcx, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_take));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 10LL));
(void)(ache_u_emit_jcc(4LL, ache_v_take));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_scan));
(void)(ache_u_label_define(ache_v_take));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_sub_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_slice_it = ache_u_label_new(); (void)ache_v_slice_it;
(void)(ache_u_emit_jcc(4LL, ache_v_slice_it));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rcx, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 13LL));
(void)(ache_u_emit_jcc(5LL, ache_v_slice_it));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_slice_it));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_xor_rr(ache_v_rsi, ache_v_rsi));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -32LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 9LL)));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 19LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rcx, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-8LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_top));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 139LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 139LL)));
(void)(ache_u_emit_prologue(4LL));
(void)(ache_u_emit_spill_args(1LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 32LL)));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 18LL)));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_top = ache_u_label_new(); (void)ache_v_top;
int64_t ache_v_done = ache_u_label_new(); (void)ache_v_done;
(void)(ache_u_label_define(ache_v_top));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rsi, ache_v_rcx, ache_v_rax, 3LL, 0LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 30LL)));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 19LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_top));
(void)(ache_u_label_define(ache_v_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_epilogue());
}
}
void ache_u_native_path() {
if ((ache_arr_get(ache_v_rt_used, 72LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 72LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); int64_t _a2 = ache_arr_get(ache_v_rt, 3LL); int64_t _a3 = ache_u_trap("path_join: result too large"); ache_u_emit_path_join(_a0, _a1, _a2, _a3); }));
}
if ((ache_arr_get(ache_v_rt_used, 73LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 73LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 9LL); ache_u_emit_path_dir(_a0, _a1); }));
}
if ((ache_arr_get(ache_v_rt_used, 74LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 74LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 9LL); ache_u_emit_path_base(_a0, _a1); }));
}
if ((ache_arr_get(ache_v_rt_used, 75LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 75LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 9LL); bool _a2 = false; ache_u_emit_path_ext_stem(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 76LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 76LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 9LL); bool _a2 = true; ache_u_emit_path_ext_stem(_a0, _a1, _a2); }));
}
}
void ache_u_native_env() {
if ((ache_arr_get(ache_v_rt_used, 106LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 106LL)));
(void)(ache_u_emit_prologue(6LL));
(void)(ache_u_emit_mov_store_rbp(-8LL, ache_v_rdi));
int64_t ache_v_absent = ache_u_label_new(); (void)ache_v_absent;
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rdi, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_absent));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 80LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_scan_envp = ache_u_label_new(); (void)ache_v_scan_envp;
(void)(ache_u_emit_jcc(4LL, ache_v_scan_envp));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rax, 0LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rcx));
int64_t ache_v_ov_next = ache_u_label_new(); (void)ache_v_ov_next;
int64_t ache_v_ov_compare = ache_u_label_new(); (void)ache_v_ov_compare;
int64_t ache_v_ov_mismatch = ache_u_label_new(); (void)ache_v_ov_mismatch;
int64_t ache_v_ov_matched = ache_u_label_new(); (void)ache_v_ov_matched;
(void)(ache_u_label_define(ache_v_ov_next));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_test_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_emit_jcc(4LL, ache_v_scan_envp));
(void)(ache_u_emit_dec_rr(ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rcx));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 16LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rax, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_label_define(ache_v_ov_compare));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_ov_matched));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -24LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rdx, ache_v_rsi, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rdx));
(void)(ache_u_emit_jcc(5LL, ache_v_ov_mismatch));
(void)(ache_u_emit_inc_rr(ache_v_rcx));
(void)(ache_u_emit_jmp(ache_v_ov_compare));
(void)(ache_u_label_define(ache_v_ov_matched));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -24LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rsi, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 61LL));
int64_t ache_v_ov_value = ache_u_label_new(); (void)ache_v_ov_value;
(void)(ache_u_emit_jcc(4LL, ache_v_ov_value));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 1LL));
(void)(ache_u_emit_jcc(4LL, ache_v_absent));
(void)(ache_u_emit_jmp(ache_v_ov_next));
(void)(ache_u_label_define(ache_v_ov_value));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_ov_mismatch));
(void)(ache_u_emit_jmp(ache_v_ov_next));
(void)(ache_u_label_define(ache_v_scan_envp));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 16LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_imul_imm8(ache_v_rax, ache_v_rax, 8LL));
(void)(({ int64_t _a0 = ache_v_rcx; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 24LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
int64_t ache_v_next_entry = ache_u_label_new(); (void)ache_v_next_entry;
int64_t ache_v_compare = ache_u_label_new(); (void)ache_v_compare;
int64_t ache_v_mismatch = ache_u_label_new(); (void)ache_v_mismatch;
int64_t ache_v_matched = ache_u_label_new(); (void)ache_v_matched;
(void)(ache_u_label_define(ache_v_next_entry));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rcx, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_absent));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rcx, ache_v_rcx));
(void)(ache_u_label_define(ache_v_compare));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_matched));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -24LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rdx, ache_v_rsi, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rdx));
(void)(ache_u_emit_jcc(5LL, ache_v_mismatch));
(void)(ache_u_emit_inc_rr(ache_v_rcx));
(void)(ache_u_emit_jmp(ache_v_compare));
(void)(ache_u_label_define(ache_v_matched));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -24LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rsi, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 61LL));
(void)(ache_u_emit_jcc(5LL, ache_v_mismatch));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_mismatch));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_add_imm8(ache_v_rax, 8LL));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_next_entry));
(void)(ache_u_label_define(ache_v_absent));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 102LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 102LL)));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 106LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_have_value = ache_u_label_new(); (void)ache_v_have_value;
(void)(ache_u_emit_jcc(5LL, ache_v_have_value));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_u_pool(""); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_label_define(ache_v_have_value));
(void)(ache_u_emit_ret());
}
if ((ache_arr_get(ache_v_rt_used, 103LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 103LL)));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 106LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(5LL, ache_v_rax));
(void)(ache_u_emit_ret());
}
if ((ache_arr_get(ache_v_rt_used, 144LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 144LL)));
(void)(ache_u_emit_prologue(7LL));
(void)(ache_u_emit_spill_args(2LL));
int64_t ache_v_bad = ache_u_label_new(); (void)ache_v_bad;
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_bad));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("="); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 26LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(13LL, ache_v_bad));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 80LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_have_overlay = ache_u_label_new(); (void)ache_v_have_overlay;
(void)(ache_u_emit_jcc(5LL, ache_v_have_overlay));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 18LL)));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 80LL; ache_u_emit_mov_store_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_label_define(ache_v_have_overlay));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_alu_imm32(0LL, ache_v_rdi, 2LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -24LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 61LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -40LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_inc_rr(ache_v_rdi));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -32LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_inc_rr(ache_v_rcx));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -48LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -40LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 19LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_bad));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 145LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 145LL)));
(void)(ache_u_emit_prologue(7LL));
(void)(ache_u_emit_spill_args(1LL));
int64_t ache_v_bad = ache_u_label_new(); (void)ache_v_bad;
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_bad));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("="); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 26LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(13LL, ache_v_bad));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 80LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_have_overlay = ache_u_label_new(); (void)ache_v_have_overlay;
(void)(ache_u_emit_jcc(5LL, ache_v_have_overlay));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 18LL)));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 80LL; ache_u_emit_mov_store_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_label_define(ache_v_have_overlay));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_alu_imm32(0LL, ache_v_rdi, 2LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -24LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 1LL));
(void)(ache_u_emit_inc_rr(ache_v_rcx));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -48LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -40LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 19LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_bad));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 146LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 146LL)));
(void)(ache_u_emit_prologue(2LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 4096LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-8LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rsi, 4096LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 79LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_cwd_ok = ache_u_label_new(); (void)ache_v_cwd_ok;
(void)(ache_u_emit_jcc(13LL, ache_v_cwd_ok));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_u_pool(""); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_cwd_ok));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -8LL));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 147LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 147LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 80LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
(void)(ache_u_emit_ret());
}
if ((ache_arr_get(ache_v_rt_used, 148LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 148LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 39LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_ret());
}
if ((ache_arr_get(ache_v_rt_used, 104LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 104LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 577LL));
(void)(ache_u_emit_jmp(ache_arr_get(ache_v_rt, 107LL)));
}
if ((ache_arr_get(ache_v_rt_used, 105LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 105LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 1089LL));
(void)(ache_u_emit_jmp(ache_arr_get(ache_v_rt, 107LL)));
}
if ((ache_arr_get(ache_v_rt_used, 107LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 107LL)));
(void)(ache_u_emit_prologue(6LL));
(void)(ache_u_emit_spill_args(3LL));
int64_t ache_v_fail = ache_u_label_new(); (void)ache_v_fail;
int64_t ache_v_not_stdout = ache_u_label_new(); (void)ache_v_not_stdout;
int64_t ache_v_not_stderr = ache_u_label_new(); (void)ache_v_not_stderr;
int64_t ache_v_do_write = ache_u_label_new(); (void)ache_v_do_write;
int64_t ache_v_finish = ache_u_label_new(); (void)ache_v_finish;
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("/dev/stdout"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_not_stdout));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_do_write));
(void)(ache_u_label_define(ache_v_not_stdout));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("/dev/stderr"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_not_stderr));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 2LL));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_do_write));
(void)(ache_u_label_define(ache_v_not_stderr));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("/dev/stdin"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_fail));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -24LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 438LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 2LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_fail));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_do_write));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_finish));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -32LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 3LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_fail));
(void)(ache_u_label_define(ache_v_finish));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_setcc(4LL, ache_v_rax));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_fail));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_epilogue());
}
}
void ache_u_native_dir() {
if ((ache_arr_get(ache_v_rt_used, 110LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 110LL)));
(void)(ache_u_emit_prologue(13LL));
(void)(ache_u_emit_spill_args(1LL));
(void)(ache_u_emit_mov_imm32(ache_v_rsi, 65536LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 2LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
int64_t ache_v_open_fail = ache_u_label_new(); (void)ache_v_open_fail;
(void)(ache_u_emit_jcc(12LL, ache_v_open_fail));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 18LL)));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 32768LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-56LL, ache_v_rax));
int64_t ache_v_read_chunk = ache_u_label_new(); (void)ache_v_read_chunk;
int64_t ache_v_read_done = ache_u_label_new(); (void)ache_v_read_done;
int64_t ache_v_read_fail = ache_u_label_new(); (void)ache_v_read_fail;
int64_t ache_v_entry = ache_u_label_new(); (void)ache_v_entry;
int64_t ache_v_next_entry = ache_u_label_new(); (void)ache_v_next_entry;
int64_t ache_v_keep = ache_u_label_new(); (void)ache_v_keep;
int64_t ache_v_scan = ache_u_label_new(); (void)ache_v_scan;
int64_t ache_v_scanned = ache_u_label_new(); (void)ache_v_scanned;
(void)(ache_u_label_define(ache_v_read_chunk));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -56LL));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 32768LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 217LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_cmp_imm8(ache_v_rax, -4LL));
(void)(ache_u_emit_jcc(4LL, ache_v_read_chunk));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_read_fail));
(void)(ache_u_emit_jcc(4LL, ache_v_read_done));
(void)(ache_u_emit_mov_store_rbp(-64LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-72LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_entry));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -72LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -64LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(3LL, ache_v_read_chunk));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -56LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-80LL, ache_v_rcx));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rcx, 16LL));
(void)(ache_u_emit_alu_imm32(4LL, ache_v_rax, 65535LL));
(void)(ache_u_emit_mov_store_rbp(-88LL, ache_v_rax));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 21LL));
(void)(ache_u_emit_jcc(2LL, ache_v_read_fail));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -72LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -64LL));
(void)(ache_u_emit_cmp_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_jcc(7LL, ache_v_read_fail));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-104LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_scan));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -104LL));
(void)(ache_u_emit_add_imm8(ache_v_rax, 20LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -88LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(7LL, ache_v_read_fail));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -80LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -104LL));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rcx, ache_v_rax, 0LL, 19LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_scanned));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -104LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-104LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_scan));
(void)(ache_u_label_define(ache_v_scanned));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -80LL));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rcx, 19LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 46LL));
(void)(ache_u_emit_jcc(5LL, ache_v_keep));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -104LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 1LL));
(void)(ache_u_emit_jcc(4LL, ache_v_next_entry));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 2LL));
(void)(ache_u_emit_jcc(5LL, ache_v_keep));
(void)(ache_u_emit_movzx_byte_mem(ache_v_rax, ache_v_rcx, 20LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 46LL));
(void)(ache_u_emit_jcc(4LL, ache_v_next_entry));
(void)(ache_u_label_define(ache_v_keep));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -104LL));
(void)(ache_u_emit_inc_rr(ache_v_rdi));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-96LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -80LL));
(void)(ache_u_emit_add_imm8(ache_v_rsi, 19LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -104LL));
(void)(ache_u_emit_inc_rr(ache_v_rdx));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -96LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 19LL)));
(void)(ache_u_label_define(ache_v_next_entry));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -72LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -88LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-72LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_entry));
(void)(ache_u_label_define(ache_v_read_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 3LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_shift_imm8(5LL, ache_v_rax, 1LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-72LL, ache_v_rax));
int64_t ache_v_heapify = ache_u_label_new(); (void)ache_v_heapify;
int64_t ache_v_extract = ache_u_label_new(); (void)ache_v_extract;
int64_t ache_v_sorted = ache_u_label_new(); (void)ache_v_sorted;
(void)(ache_u_label_define(ache_v_heapify));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -72LL));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(12LL, ache_v_extract));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_sift_down());
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -72LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-72LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_heapify));
(void)(ache_u_label_define(ache_v_extract));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rax, 0LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-72LL, ache_v_rax));
int64_t ache_v_extract_loop = ache_u_label_new(); (void)ache_v_extract_loop;
(void)(ache_u_label_define(ache_v_extract_loop));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -72LL));
(void)(ache_u_emit_cmp_imm8(ache_v_rax, 1LL));
(void)(ache_u_emit_jcc(12LL, ache_v_sorted));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_elem_swap(-16LL, -48LL, -72LL));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -72LL));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_sift_down());
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -72LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-72LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_extract_loop));
(void)(ache_u_label_define(ache_v_sorted));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_epilogue());
(void)(ache_u_label_define(ache_v_open_fail));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("cannot open directory "); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 22LL));
(void)(ache_u_emit_jmp(ache_arr_get(ache_v_rt, 116LL)));
(void)(ache_u_label_define(ache_v_read_fail));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("cannot read directory "); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 22LL));
(void)(ache_u_emit_jmp(ache_arr_get(ache_v_rt, 116LL)));
}
if ((ache_arr_get(ache_v_rt_used, 111LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 111LL)));
(void)(ache_u_emit_stat_probe(1LL));
}
if ((ache_arr_get(ache_v_rt_used, 112LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 112LL)));
(void)(ache_u_emit_fs_op(0LL));
}
if ((ache_arr_get(ache_v_rt_used, 113LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 113LL)));
(void)(ache_u_emit_prologue(4LL));
(void)(ache_u_emit_spill_args(1LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 18LL)));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_tb_loop = ache_u_label_new(); (void)ache_v_tb_loop;
int64_t ache_v_tb_done = ache_u_label_new(); (void)ache_v_tb_done;
(void)(ache_u_label_define(ache_v_tb_loop));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(3LL, ache_v_tb_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_movzx_byte_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 0LL, 0LL));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 19LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_tb_loop));
(void)(ache_u_label_define(ache_v_tb_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 114LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 114LL)));
(void)(ache_u_emit_prologue(4LL));
(void)(ache_u_emit_spill_args(1LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rdi, 0LL));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_fb_check = ache_u_label_new(); (void)ache_v_fb_check;
int64_t ache_v_fb_checked = ache_u_label_new(); (void)ache_v_fb_checked;
(void)(ache_u_label_define(ache_v_fb_check));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(3LL, ache_v_fb_checked));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_dec_rr(ache_v_rax));
(void)(ache_u_emit_alu_imm32(7LL, ache_v_rax, 254LL));
(void)(ache_u_emit_jcc(7LL, ache_arr_get(ache_v_rt, 115LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_fb_check));
(void)(ache_u_label_define(ache_v_fb_checked));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_inc_rr(ache_v_rdi));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_fb_fill = ache_u_label_new(); (void)ache_v_fb_fill;
int64_t ache_v_fb_done = ache_u_label_new(); (void)ache_v_fb_done;
(void)(ache_u_label_define(ache_v_fb_fill));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -16LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(3LL, ache_v_fb_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -32LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rdx));
(void)(ache_u_emit_mov_byte_mem_reg(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_fb_fill));
(void)(ache_u_label_define(ache_v_fb_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -16LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_epilogue());
}
if ((ache_arr_get(ache_v_rt_used, 115LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 115LL)));
const char* ache_v_fb_msg = "from_bytes: byte out of range\n"; (void)ache_v_fb_msg;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_fb_msg); int64_t _a1 = ache_str_len(ache_v_fb_msg); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 116LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 116LL)));
(void)(ache_u_emit_push(ache_v_rbx));
(void)(ache_u_emit_push(ache_v_r12));
(void)(ache_u_emit_push(ache_v_r13));
(void)(ache_u_emit_mov_rr(ache_v_rbx, ache_v_rdi));
(void)(ache_u_emit_mov_rr(ache_v_r12, ache_v_rsi));
(void)(ache_u_emit_mov_rr(ache_v_r13, ache_v_rdx));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_r12));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_r13));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rbx));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_rr(ache_v_rdx, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(ache_u_emit_mov_rr(ache_v_rsi, ache_v_rbx));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(({ int64_t _a0 = ache_v_rsi; int64_t _a1 = ache_u_pool("\n"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_mov_imm32(ache_v_rdx, 1LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 2LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 60LL));
(void)(ache_u_emit_syscall());
}
}
void ache_u_native_runtime() {
(void)(({ AcheArray* _a = ache_v_rt_used; int64_t _i = 1LL; int64_t _v = (int64_t)(uintptr_t)(1LL); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ AcheArray* _a = ache_v_rt_used; int64_t _i = 5LL; int64_t _v = (int64_t)(uintptr_t)(1LL); ache_arr_set(_a, _i, _v); _v; }));
(void)(ache_u_close_rt());
if ((ache_arr_get(ache_v_rt_used, 2LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 2LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 0LL); int64_t _a1 = 0LL; int64_t _a2 = ache_u_trap("out of memory"); ache_u_emit_arena_alloc(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 3LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_memcpy());
}
if ((ache_arr_get(ache_v_rt_used, 4LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 4LL)));
int64_t ache_v_slow = ache_u_label_new(); (void)ache_v_slow;
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 32LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_cmp_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_jcc(5LL, ache_v_slow));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 40LL; ache_u_emit_mov_load_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_ret());
(void)(ache_u_label_define(ache_v_slow));
int64_t ache_v_scan = ache_u_label_new(); (void)ache_v_scan;
int64_t ache_v_strlen_scan = ache_u_label_new(); (void)ache_v_strlen_scan;
(void)(ache_u_emit_mov_imm64(ache_v_rcx, 0x7f4a7c15LL, 0x9e3779b9LL));
(void)(ache_u_emit_imul_rr(ache_v_rcx, ache_v_rdi));
(void)(ache_u_emit_shift_imm8(5LL, ache_v_rcx, 58LL));
(void)(ache_u_emit_shift_imm8(4LL, ache_v_rcx, 4LL));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = ((int64_t)((uint64_t)(64LL) + (uint64_t)(((int64_t)((uint64_t)(8LL) * (uint64_t)((ache_v_globals_native)->len)))))); ache_u_emit_lea_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rcx, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rdi));
(void)(ache_u_emit_jcc(5LL, ache_v_scan));
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rcx, 8LL));
(void)(ache_u_emit_ret());
(void)(ache_u_label_define(ache_v_scan));
(void)(ache_u_emit_push(ache_v_rcx));
(void)(ache_u_emit_call(ache_v_strlen_scan));
(void)(ache_u_emit_pop(ache_v_rcx));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 0LL, ache_v_rdi));
(void)(ache_u_emit_mov_store_mem(ache_v_rcx, 8LL, ache_v_rax));
(void)(ache_u_emit_ret());
(void)(ache_u_label_define(ache_v_strlen_scan));
(void)(ache_u_emit_strlen());
}
if ((ache_arr_get(ache_v_rt_used, 5LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 5LL)));
(void)(ache_u_emit_write_all());
}
if ((ache_arr_get(ache_v_rt_used, 6LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 6LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); int64_t _a2 = ache_arr_get(ache_v_rt, 3LL); int64_t _a3 = ache_u_trap("strcat: result too large"); ache_u_emit_strcat(_a0, _a1, _a2, _a3); }));
}
if ((ache_arr_get(ache_v_rt_used, 7LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 7LL)));
(void)(ache_u_emit_strcmp());
}
if ((ache_arr_get(ache_v_rt_used, 8LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 8LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 2LL); int64_t _a1 = ache_arr_get(ache_v_rt, 3LL); ache_u_emit_str(_a0, _a1); }));
}
if ((ache_arr_get(ache_v_rt_used, 9LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 9LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); int64_t _a2 = ache_arr_get(ache_v_rt, 3LL); int64_t _a3 = ache_u_trap("slice out of bounds"); ache_u_emit_slice(_a0, _a1, _a2, _a3); }));
}
if ((ache_arr_get(ache_v_rt_used, 10LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 10LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_u_trap("byte index out of bounds"); ache_u_emit_byte_at(_a0, _a1); }));
}
if ((ache_arr_get(ache_v_rt_used, 11LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 11LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 2LL); int64_t _a1 = ache_u_trap("chr out of range"); ache_u_emit_chr(_a0, _a1); }));
}
if ((ache_arr_get(ache_v_rt_used, 12LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 12LL)));
(void)(({ int64_t _a0 = ache_u_trap("division by zero"); int64_t _a1 = ache_u_trap("division overflow"); ache_u_emit_div_checked(_a0, _a1); }));
}
if ((ache_arr_get(ache_v_rt_used, 13LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 13LL)));
(void)(ache_u_emit_mod_checked(ache_u_trap("division by zero")));
}
if ((ache_arr_get(ache_v_rt_used, 14LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 14LL)));
(void)(ache_u_emit_shift_checked(4LL, ache_u_trap("shift count out of range")));
}
if ((ache_arr_get(ache_v_rt_used, 15LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 15LL)));
(void)(ache_u_emit_shift_checked(7LL, ache_u_trap("shift count out of range")));
}
if ((ache_arr_get(ache_v_rt_used, 16LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 16LL)));
(void)(ache_u_emit_is_digit());
}
if ((ache_arr_get(ache_v_rt_used, 60LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 60LL)));
(void)(ache_u_emit_is_hex_digit());
}
if ((ache_arr_get(ache_v_rt_used, 17LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 17LL)));
(void)(ache_u_emit_contains(ache_arr_get(ache_v_rt, 26LL)));
}
if ((ache_arr_get(ache_v_rt_used, 26LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 26LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); ache_u_emit_index_of(_a0, _a1); }));
}
if ((ache_arr_get(ache_v_rt_used, 33LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 33LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); bool _a2 = false; ache_u_emit_case(_a0, _a1, _a2); }));
}
if ((ache_arr_get(ache_v_rt_used, 34LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 34LL)));
(void)(({ int64_t _a0 = ache_arr_get(ache_v_rt, 4LL); int64_t _a1 = ache_arr_get(ache_v_rt, 2LL); int64_t _a2 = ache_arr_get(ache_v_rt, 3LL); int64_t _a3 = ache_u_trap("replace: result too large"); ache_u_emit_replace(_a0, _a1, _a2, _a3); }));
}
(void)(ache_u_native_str1());
(void)(ache_u_native_str2());
(void)(ache_u_native_str3());
(void)(ache_u_native_str4());
(void)(ache_u_native_path());
(void)(ache_u_native_time());
(void)(ache_u_native_arr());
(void)(ache_u_native_sort());
(void)(ache_u_native_env());
(void)(ache_u_native_dir());
(void)(ache_u_native_stdin());
(void)(ache_u_native_arrays());
(void)(ache_u_native_split());
(void)(ache_u_native_io());
(void)(ache_u_native_maps());
if ((ache_arr_get(ache_v_rt_used, 25LL) == 1LL)) {
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 25LL)));
(void)(ache_u_emit_prologue(9LL));
(void)(ache_u_emit_spill_args(2LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -16LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_store_rbp(-56LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 1LL));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_join_sum = ache_u_label_new(); (void)ache_v_join_sum;
int64_t ache_v_join_alloc = ache_u_label_new(); (void)ache_v_join_alloc;
(void)(ache_u_label_define(ache_v_join_sum));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_join_alloc));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rdi, ache_v_rdi, ache_v_rax, 3LL, 0LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -24LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -24LL));
(void)(ache_u_emit_cmp_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_jcc(2LL, ache_u_trap("join: result too large")));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -56LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(2LL, ache_u_trap("join: result too large")));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_join_sum));
(void)(ache_u_label_define(ache_v_join_alloc));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -24LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 2LL)));
(void)(ache_u_emit_mov_store_rbp(-40LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
int64_t ache_v_join_copy = ache_u_label_new(); (void)ache_v_join_copy;
int64_t ache_v_join_elem = ache_u_label_new(); (void)ache_v_join_elem;
int64_t ache_v_join_done = ache_u_label_new(); (void)ache_v_join_done;
(void)(ache_u_label_define(ache_v_join_copy));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rcx, ache_v_rcx, 0LL));
(void)(ache_u_emit_cmp_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_jcc(13LL, ache_v_join_done));
(void)(ache_u_emit_test_rr(ache_v_rax, ache_v_rax));
(void)(ache_u_emit_jcc(4LL, ache_v_join_elem));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -40LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -56LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -56LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_label_define(ache_v_join_elem));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -8LL));
(void)(ache_u_emit_mov_load_mem(ache_v_rdi, ache_v_rdi, 16LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -32LL));
(void)(ache_u_emit_mov_load_indexed(ache_v_rax, ache_v_rdi, ache_v_rcx, 3LL, 0LL));
(void)(ache_u_emit_mov_store_rbp(-64LL, ache_v_rax));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 4LL)));
(void)(ache_u_emit_mov_store_rbp(-72LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdi, -40LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_add_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rsi, -64LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rdx, -72LL));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 3LL)));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -72LL));
(void)(ache_u_emit_add_rr(ache_v_rax, ache_v_rcx));
(void)(ache_u_emit_mov_store_rbp(-48LL, ache_v_rax));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -32LL));
(void)(ache_u_emit_inc_rr(ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_jmp(ache_v_join_copy));
(void)(ache_u_label_define(ache_v_join_done));
(void)(ache_u_emit_mov_load_rbp(ache_v_rcx, -40LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -48LL));
(void)(ache_u_emit_add_rr(ache_v_rcx, ache_v_rax));
(void)(ache_u_emit_mov_byte_mem_imm(ache_v_rcx, 0LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, -40LL));
(void)(ache_u_emit_epilogue());
}
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 1LL)));
(void)(ache_u_emit_prologue(4LL));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = ache_u_alt_stack_at(); ache_u_emit_lea_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_xor_rr(ache_v_rsi, ache_v_rsi));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rsi));
(void)(ache_u_emit_mov_store_rbp(-8LL, ache_v_rsi));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 65536LL));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_lea_rbp(ache_v_rdi, -32LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 131LL));
(void)(ache_u_emit_syscall());
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_u_trap("stack overflow"); ache_u_emit_lea_rip(_a0, _a1); }));
(void)(ache_u_emit_mov_store_rbp(-32LL, ache_v_rax));
(void)(ache_u_emit_mov_store_rbp(-16LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0x0C000000LL));
(void)(ache_u_emit_mov_store_rbp(-24LL, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rdi, 11LL));
(void)(ache_u_emit_lea_rbp(ache_v_rsi, -32LL));
(void)(ache_u_emit_xor_rr(ache_v_rdx, ache_v_rdx));
(void)(ache_u_emit_mov_imm32(ache_v_r10, 8LL));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 13LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_emit_epilogue());
int64_t ache_v_i = 1LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = (ache_v_trap_texts)->len; (_a0 < _a1); })) {
(void)(ache_u_label_define(ache_arr_get(ache_v_trap_labels, ache_v_i)));
const char* ache_v_msg = ache_strcat(((const char*)(uintptr_t)ache_arr_get(ache_v_trap_texts, ache_v_i)), "\n"); (void)ache_v_msg;
(void)(({ int64_t _a0 = ache_u_pool(ache_v_msg); int64_t _a1 = ache_str_len(ache_v_msg); int64_t _a2 = ache_arr_get(ache_v_rt, 5LL); ache_u_emit_trap_stub(_a0, _a1, _a2); }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
int64_t ache_u_alt_stack_at() {
return ((int64_t)((uint64_t)(((int64_t)((uint64_t)(64LL) + (uint64_t)(((int64_t)((uint64_t)(8LL) * (uint64_t)((ache_v_globals_native)->len))))))) + (uint64_t)(1024LL)));
}
int64_t ache_u_reserve_frame() {
(void)((ache_v_next_slot = 0LL));
(void)(ache_u_locals_truncate_native(0LL));
(void)(ache_u_emit_prologue(1LL));
return ((int64_t)((uint64_t)((ache_v_code)->len) - (uint64_t)(4LL)));
}
void ache_u_close_frame(__attribute__((unused)) int64_t ache_v_pos) {
int64_t ache_v_n = ache_u_frame_bytes(ache_v_next_slot); (void)ache_v_n;
int64_t ache_v_i = 0LL; (void)ache_v_i;
while ((ache_v_i < 4LL)) {
(void)(({ AcheArray* _a = ache_v_code; int64_t _i = ((int64_t)((uint64_t)(ache_v_pos) + (uint64_t)(ache_v_i))); int64_t _v = (int64_t)(uintptr_t)((ache_shr(ache_v_n, ((int64_t)((uint64_t)(8LL) * (uint64_t)(ache_v_i)))) & 255LL)); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
(void)(ache_u_emit_mov_imm32(ache_v_rax, 0LL));
(void)(ache_u_emit_epilogue());
}
void ache_u_check_top_name(__attribute__((unused)) const char* ache_v_name) {
if ((ache_u_has_rt_prefix(ache_v_name) && ache_u_is_cc_name(ache_v_name))) {
(void)(({ int64_t _v = ache_v_cc_decl_count; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_cc_decl_count = _v; _v; }));
}
else {
(void)(ache_u_check_decl_name(ache_v_name));
}
}
void ache_u_check_acyclic(__attribute__((unused)) int64_t ache_v_sid) {
if ((ache_arr_get(ache_v_cycle_marks, ache_v_sid) == 2LL)) {
return;
}
if ((ache_arr_get(ache_v_cycle_marks, ache_v_sid) == 1LL)) {
(void)(ache_u_fail_native(ache_strcat("recursive type ", ((const char*)(uintptr_t)ache_arr_get(ache_v_struct_names, ache_v_sid)))));
}
(void)(({ AcheArray* _a = ache_v_cycle_marks; int64_t _i = ache_v_sid; int64_t _v = (int64_t)(uintptr_t)(1LL); ache_arr_set(_a, _i, _v); _v; }));
int64_t ache_v_j = 0LL; (void)ache_v_j;
while (({ int64_t _a0 = ache_v_j; int64_t _a1 = ache_arr_get(ache_v_struct_field_count, ache_v_sid); (_a0 < _a1); })) {
int64_t ache_v_fk = ({ AcheArray* _a0 = ache_v_field_kinds; int64_t _a1 = ({ int64_t _a0 = ache_arr_get(ache_v_struct_field_at, ache_v_sid); int64_t _a1 = ache_v_j; ((int64_t)((uint64_t)(_a0) + (uint64_t)(_a1))); }); ache_arr_get(_a0, _a1); }); (void)ache_v_fk;
if (((ache_v_fk >= 100LL) && (ache_v_fk < 100000LL))) {
(void)(ache_u_check_acyclic(((int64_t)((uint64_t)(ache_v_fk) - (uint64_t)(100LL)))));
}
(void)(({ int64_t _v = ache_v_j; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_j = _v; _v; }));
}
(void)(({ AcheArray* _a = ache_v_cycle_marks; int64_t _i = ache_v_sid; int64_t _v = (int64_t)(uintptr_t)(2LL); ache_arr_set(_a, _i, _v); _v; }));
}
void ache_u_collect_native(__attribute__((unused)) int64_t ache_v_prog) {
int64_t ache_v_i = ache_arr_get(ache_v_nchild, ache_v_prog); (void)ache_v_i;
while ((ache_v_i >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)), "struct") == 0)) {
if (((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)), "int") == 0) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)), "bool") == 0)) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)), "string") == 0)) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)), "float") == 0))) {
(void)(ache_u_fail_native(ache_strcat("type name ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)))));
}
(void)(ache_u_check_top_name(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i))));
int64_t ache_v_sid = (ache_v_struct_names)->len; (void)ache_v_sid;
if ((ache_v_sid >= 99900LL)) {
(void)(ache_u_fail_native("too many struct types"));
}
(void)(({ AcheArray* _a0 = ache_v_struct_names; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(ache_arr_push(ache_v_struct_field_at, (int64_t)(uintptr_t)(0LL)));
(void)(ache_arr_push(ache_v_struct_field_count, (int64_t)(uintptr_t)(0LL)));
(void)(ache_arr_push(ache_v_cycle_marks, (int64_t)(uintptr_t)(0LL)));
(void)(({ AcheMap* _a0 = ache_v_struct_idx; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); int64_t _a2 = ache_v_sid; ache_map_set(_a0, _a1, _a2); }));
}
else if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)), "enum") == 0)) {
if (((((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)), "int") == 0) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)), "bool") == 0)) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)), "string") == 0)) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)), "float") == 0))) {
(void)(ache_u_fail_native(ache_strcat("type name ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)))));
}
if (ache_u_has_rt_prefix(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)))) {
(void)(ache_u_fail_native(ache_strcat("reserved name ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)))));
}
if (({ AcheMap* _a0 = ache_v_top_names; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); ache_map_has(_a0, _a1); })) {
(void)(ache_u_fail_native(ache_strcat("duplicate declaration ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)))));
}
(void)(({ AcheMap* _a0 = ache_v_top_names; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); int64_t _a2 = 1LL; ache_map_set(_a0, _a1, _a2); }));
int64_t ache_v_eid = (ache_v_enum_names)->len; (void)ache_v_eid;
(void)(({ AcheArray* _a0 = ache_v_enum_names; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(ache_arr_push(ache_v_enum_var_at, (int64_t)(uintptr_t)(0LL)));
(void)(ache_arr_push(ache_v_enum_var_count, (int64_t)(uintptr_t)(0LL)));
(void)(({ AcheMap* _a0 = ache_v_enum_idx; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); int64_t _a2 = ache_v_eid; ache_map_set(_a0, _a1, _a2); }));
}
(void)((ache_v_i = ache_arr_get(ache_v_nnext, ache_v_i)));
}
(void)((ache_v_i = ache_arr_get(ache_v_nchild, ache_v_prog)));
while ((ache_v_i >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)), "fn") == 0)) {
(void)(ache_u_check_top_name(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i))));
(void)(({ AcheArray* _a0 = ache_v_functions_native; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(({ AcheArray* _a0 = ache_v_fn_labels; int64_t _a1 = ache_u_label_new(); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
int64_t ache_v_ret = 7LL; (void)ache_v_ret;
int64_t ache_v_ar = 0LL; (void)ache_v_ar;
int64_t ache_v_p = ache_arr_get(ache_v_nchild, ache_v_i); (void)ache_v_p;
while (((ache_v_p >= 0LL) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_p)), "param") == 0))) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)), "->") == 0)) {
(void)((ache_v_ret = ache_u_native_type(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); })))));
}
else {
(void)(ache_u_check_decl_name(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p))));
(void)(({ int64_t _v = ache_v_ar; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_ar = _v; _v; }));
(void)(({ AcheArray* _a0 = ache_v_param_kinds; int64_t _a1 = ache_u_native_type(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
if ((ache_v_ar > 6LL)) {
(void)(ache_u_fail_native("more than six parameters"));
}
(void)(ache_arr_push(ache_v_fn_types, (int64_t)(uintptr_t)(ache_v_ret)));
(void)(ache_arr_push(ache_v_fn_counts, (int64_t)(uintptr_t)(ache_v_ar)));
(void)(({ AcheArray* _a0 = ache_v_fn_param_at; int64_t _a1 = ({ int64_t _a0 = (ache_v_param_kinds)->len; int64_t _a1 = ache_v_ar; ((int64_t)((uint64_t)(_a0) - (uint64_t)(_a1))); }); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
else if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)), "let") == 0)) {
(void)(ache_u_check_top_name(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i))));
(void)(({ AcheArray* _a0 = ache_v_globals_native; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(ache_arr_push(ache_v_global_k, (int64_t)(uintptr_t)(1LL)));
(void)(({ AcheArray* _a0 = ache_v_global_mut; int64_t _a1 = ache_arr_get(ache_v_nflag, ache_v_i); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
}
else if (((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)), "struct") == 0) || (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)), "enum") == 0))) {
}
else {
(void)(ache_u_fail_native(ache_strcat("declaration ", ((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)))));
}
(void)((ache_v_i = ache_arr_get(ache_v_nnext, ache_v_i)));
}
(void)((ache_v_i = ache_arr_get(ache_v_nchild, ache_v_prog)));
while ((ache_v_i >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)), "struct") == 0)) {
int64_t ache_v_sid = ache_u_find_struct(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i))); (void)ache_v_sid;
(void)(({ AcheArray* _a = ache_v_struct_field_at; int64_t _i = ache_v_sid; int64_t _v = (int64_t)(uintptr_t)((ache_v_field_names)->len); ache_arr_set(_a, _i, _v); _v; }));
int64_t ache_v_p = ache_arr_get(ache_v_nchild, ache_v_i); (void)ache_v_p;
while ((ache_v_p >= 0LL)) {
const char* ache_v_key = ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); const char* _a2 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); ache_concat(3, (const char*[]){_a0, ".", _a2}); }); (void)ache_v_key;
if (ache_map_has(ache_v_field_idx, ache_v_key)) {
(void)(ache_u_fail_native(ache_strcat("duplicate field ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)))));
}
(void)(({ AcheMap* _a0 = ache_v_field_idx; const char* _a1 = ache_v_key; int64_t _a2 = ((int64_t)((uint64_t)(ache_arr_get(ache_v_struct_field_count, ache_v_sid)) + (uint64_t)(1LL))); ache_map_set(_a0, _a1, _a2); }));
(void)(({ AcheArray* _a0 = ache_v_field_names; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(({ AcheArray* _a0 = ache_v_field_kinds; int64_t _a1 = ache_u_native_type(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(({ AcheArray* _a = ache_v_struct_field_count; int64_t _i = ache_v_sid; int64_t _o = ache_arr_get(_a, _i); int64_t _v = (int64_t)((uint64_t)(_o) + (uint64_t)(1LL)); ache_arr_set(_a, _i, _v); _v; }));
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
}
else if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)), "enum") == 0)) {
int64_t ache_v_eid = ache_u_find_enum(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i))); (void)ache_v_eid;
(void)(({ AcheArray* _a = ache_v_enum_var_at; int64_t _i = ache_v_eid; int64_t _v = (int64_t)(uintptr_t)((ache_v_var_names)->len); ache_arr_set(_a, _i, _v); _v; }));
int64_t ache_v_p = ache_arr_get(ache_v_nchild, ache_v_i); (void)ache_v_p;
while ((ache_v_p >= 0LL)) {
const char* ache_v_key = ({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)); const char* _a2 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); ache_concat(3, (const char*[]){_a0, ".", _a2}); }); (void)ache_v_key;
if (ache_map_has(ache_v_variant_idx, ache_v_key)) {
(void)(ache_u_fail_native(ache_strcat("duplicate variant ", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)))));
}
(void)(({ AcheMap* _a0 = ache_v_variant_idx; const char* _a1 = ache_v_key; int64_t _a2 = ((int64_t)((uint64_t)(ache_arr_get(ache_v_enum_var_count, ache_v_eid)) + (uint64_t)(1LL))); ache_map_set(_a0, _a1, _a2); }));
(void)(({ AcheArray* _a0 = ache_v_var_names; const char* _a1 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
if ((ache_arr_get(ache_v_nchild, ache_v_p) >= 0LL)) {
int64_t ache_v_pk = ache_u_native_type(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))); (void)ache_v_pk;
if ((ache_v_pk >= 100LL)) {
(void)(ache_u_fail_native(ache_strcat("enum payload type ", ((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); })))));
}
(void)(ache_arr_push(ache_v_var_kinds, (int64_t)(uintptr_t)(ache_v_pk)));
}
else {
(void)(ache_arr_push(ache_v_var_kinds, (int64_t)(uintptr_t)(0LL)));
}
(void)(({ AcheArray* _a = ache_v_enum_var_count; int64_t _i = ache_v_eid; int64_t _o = ache_arr_get(_a, _i); int64_t _v = (int64_t)((uint64_t)(_o) + (uint64_t)(1LL)); ache_arr_set(_a, _i, _v); _v; }));
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
}
(void)((ache_v_i = ache_arr_get(ache_v_nnext, ache_v_i)));
}
(void)((ache_v_i = 1LL));
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = (ache_v_struct_names)->len; (_a0 < _a1); })) {
(void)(ache_u_check_acyclic(ache_v_i));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
void ache_u_lower_fn_body(__attribute__((unused)) int64_t ache_v_i) {
int64_t ache_v_id = ache_u_native_fn(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i))); (void)ache_v_id;
(void)(ache_u_label_define(ache_arr_get(ache_v_fn_labels, ache_v_id)));
int64_t ache_v_patch = ache_u_reserve_frame(); (void)ache_v_patch;
(void)(ache_u_emit_spill_args(ache_arr_get(ache_v_fn_counts, ache_v_id)));
int64_t ache_v_p = ache_arr_get(ache_v_nchild, ache_v_i); (void)ache_v_p;
while (((ache_v_p >= 0LL) && (strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_p)), "param") == 0))) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)), "->") != 0)) {
(void)(({ const char* _a0 = ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_p)); int64_t _a1 = ache_u_native_type(((const char*)(uintptr_t)({ AcheArray* _a0 = ache_v_ntext; int64_t _a1 = ache_arr_get(ache_v_nchild, ache_v_p); ache_arr_get(_a0, _a1); }))); int64_t _a2 = ache_u_storage(); int64_t _a3 = 0LL; ache_u_native_local(_a0, _a1, _a2, _a3); }));
}
(void)((ache_v_p = ache_arr_get(ache_v_nnext, ache_v_p)));
}
(void)((ache_v_cur_ret = ache_arr_get(ache_v_fn_types, ache_v_id)));
(void)(ache_u_stmt_native(ache_v_p));
(void)(ache_u_close_frame(ache_v_patch));
}
void ache_u_lower_program(__attribute__((unused)) int64_t ache_v_prog) {
int64_t ache_v_i = 0LL; (void)ache_v_i;
while ((ache_v_i < ache_v_rt_count)) {
(void)(({ AcheArray* _a0 = ache_v_rt; int64_t _a1 = ache_u_label_new(); ache_arr_push(_a0, (int64_t)(uintptr_t)(_a1)); }));
(void)(ache_arr_push(ache_v_rt_used, (int64_t)(uintptr_t)(0LL)));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
(void)(ache_u_register_float_runtime());
(void)(ache_u_collect_native(ache_v_prog));
if (((ache_v_cc_decl_count != 0LL) && (ache_v_cc_decl_count != 22LL))) {
(void)(ache_u_fail_native("reserved name ache_native_cc_*"));
}
(void)(ache_u_build_name_indexes());
int64_t ache_v_entry = ache_u_native_fn("main"); (void)ache_v_entry;
int64_t ache_v_init = ache_u_label_new(); (void)ache_v_init;
(void)(ache_u_emit_mov_load_mem(ache_v_rax, ache_v_rsp, 0LL));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 16LL; ache_u_emit_mov_store_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_lea_mem(ache_v_rax, ache_v_rsp, 8LL));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 24LL; ache_u_emit_mov_store_rip_add(_a0, _a1, _a2); }));
(void)(ache_u_emit_call(ache_arr_get(ache_v_rt, 1LL)));
(void)(ache_u_emit_call(ache_v_init));
(void)(ache_u_emit_call(ache_arr_get(ache_v_fn_labels, ache_v_entry)));
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rax, 60LL));
(void)(ache_u_emit_syscall());
(void)(ache_u_label_define(ache_v_init));
int64_t ache_v_start_patch = ache_u_reserve_frame(); (void)ache_v_start_patch;
(void)(ache_u_call_rt(18LL));
int64_t ache_v_pool_home = ache_u_save_result(); (void)ache_v_pool_home;
(void)(ache_u_emit_mov_rr(ache_v_rdi, ache_v_rax));
(void)(ache_u_emit_mov_imm32(ache_v_rsi, 0LL));
(void)(ache_u_call_rt(19LL));
(void)(ache_u_emit_mov_load_rbp(ache_v_rax, ache_v_pool_home));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = 72LL; ache_u_emit_mov_store_rip_add(_a0, _a1, _a2); }));
(void)((ache_v_i = ache_arr_get(ache_v_nchild, ache_v_prog)));
int64_t ache_v_g = 3LL; (void)ache_v_g;
(void)((ache_v_init_phase = 1LL));
while ((ache_v_i >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)), "let") == 0)) {
(void)(({ int64_t _v = ache_v_g; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_g = _v; _v; }));
(void)((ache_v_init_global = ache_v_g));
(void)(ache_u_native_check_assign_alias(ache_arr_get(ache_v_nchild, ache_v_i), " "));
if (((ache_arr_get(ache_v_nflag, ache_v_i) == 1LL) && ache_u_native_aliases_immutable(ache_arr_get(ache_v_nchild, ache_v_i), " "))) {
(void)(ache_u_fail_native(ache_concat(3, (const char*[]){"cannot bind a mutable alias of an " "immutable value to '", ((const char*)(uintptr_t)ache_arr_get(ache_v_ntext, ache_v_i)), "'"})));
}
int64_t ache_v_t = ache_u_expr_native(ache_arr_get(ache_v_nchild, ache_v_i)); (void)ache_v_t;
if ((ache_v_t == 7LL)) {
(void)(ache_u_fail_native("void value"));
}
(void)(ache_u_emit_copy_value(ache_v_t));
(void)(({ AcheArray* _a = ache_v_global_k; int64_t _i = ache_v_g; int64_t _v = (int64_t)(uintptr_t)(ache_v_t); ache_arr_set(_a, _i, _v); _v; }));
(void)(({ int64_t _a0 = ache_v_rax; int64_t _a1 = ache_arr_get(ache_v_rt, 0LL); int64_t _a2 = ((int64_t)((uint64_t)(64LL) + (uint64_t)(((int64_t)((uint64_t)(ache_v_g) * (uint64_t)(8LL)))))); ache_u_emit_mov_store_rip_add(_a0, _a1, _a2); }));
}
(void)((ache_v_i = ache_arr_get(ache_v_nnext, ache_v_i)));
}
(void)((ache_v_init_phase = 0LL));
(void)(ache_u_close_frame(ache_v_start_patch));
(void)((ache_v_i = ache_arr_get(ache_v_nchild, ache_v_prog)));
while ((ache_v_i >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)), "fn") == 0)) {
(void)(ache_u_lower_fn_body(ache_v_i));
}
(void)((ache_v_i = ache_arr_get(ache_v_nnext, ache_v_i)));
}
if (ache_v_runtime_needed) {
AcheArray* ache_v_chunks = ache_v_float_runtime_chunks; (void)ache_v_chunks;
int64_t ache_v_ci = 0LL; (void)ache_v_ci;
while (({ int64_t _a0 = ache_v_ci; int64_t _a1 = (ache_v_chunks)->len; (_a0 < _a1); })) {
(void)((ache_v_tkind = ache_arr_of(1, (int64_t)(uintptr_t)(""))));
(void)((ache_v_ttext = ache_arr_of(1, (int64_t)(uintptr_t)(""))));
(void)((ache_v_tline = ache_arr_of(1, (int64_t)(uintptr_t)(0LL))));
(void)((ache_v_tcol = ache_arr_of(1, (int64_t)(uintptr_t)(0LL))));
(void)((ache_v_tp = 1LL));
(void)(ache_u_lex_all(((const char*)(uintptr_t)ache_arr_get(ache_v_chunks, ache_v_ci))));
int64_t ache_v_chunk_prog = ache_u_parse_program(); (void)ache_v_chunk_prog;
(void)((ache_v_i = ache_arr_get(ache_v_nchild, ache_v_chunk_prog)));
while ((ache_v_i >= 0LL)) {
if ((strcmp(((const char*)(uintptr_t)ache_arr_get(ache_v_nkind, ache_v_i)), "fn") == 0)) {
(void)(ache_u_lower_fn_body(ache_v_i));
}
(void)((ache_v_i = ache_arr_get(ache_v_nnext, ache_v_i)));
}
(void)(({ int64_t _v = ache_v_ci; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_ci = _v; _v; }));
}
}
else {
int64_t ache_v_id = 1LL; (void)ache_v_id;
while (({ int64_t _a0 = ache_v_id; int64_t _a1 = (ache_v_functions_native)->len; (_a0 < _a1); })) {
if (((ache_str_len(((const char*)(uintptr_t)ache_arr_get(ache_v_functions_native, ache_v_id))) >= 15LL) && (strcmp(ache_slice(((const char*)(uintptr_t)ache_arr_get(ache_v_functions_native, ache_v_id)), 0LL, 15LL), "ache_native_rt_") == 0))) {
(void)(ache_u_label_define(ache_arr_get(ache_v_fn_labels, ache_v_id)));
}
(void)(({ int64_t _v = ache_v_id; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_id = _v; _v; }));
}
(void)(ache_u_emit_ret());
}
(void)(ache_u_native_runtime());
(void)((ache_v_i = 1LL));
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = (ache_v_pool_ids)->len; (_a0 < _a1); })) {
(void)(ache_u_label_define(ache_arr_get(ache_v_pool_ids, ache_v_i)));
(void)(ache_u_emit_pool_word(((const char*)(uintptr_t)ache_arr_get(ache_v_pool_words, ache_v_i))));
(void)(ache_u_emit_u8(0LL));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
(void)((ache_v_rx_len = (ache_v_code)->len));
(void)((ache_v_data_page = ((int64_t)((uint64_t)((((int64_t)((uint64_t)(((int64_t)((uint64_t)(232LL) + (uint64_t)(ache_v_rx_len)))) + (uint64_t)(4095LL))) / 4096LL)) * (uint64_t)(4096LL)))));
while (({ int64_t _a0 = ((int64_t)((uint64_t)(232LL) + (uint64_t)((ache_v_code)->len))); int64_t _a1 = ache_v_data_page; (_a0 < _a1); })) {
(void)(ache_u_emit_u8(0LL));
}
(void)(ache_u_label_define(ache_arr_get(ache_v_rt, 0LL)));
(void)(ache_u_emit_u64(0LL));
(void)((ache_v_data_len = 8LL));
(void)((ache_v_bss_len = ((int64_t)((uint64_t)(ache_u_alt_stack_at()) + (uint64_t)(65536LL)))));
}
const char* ache_u_cli_usage() {
return "usage: ache build <file.ache> [-o <output>]\n       ache --version\n       ache --help";
}
void ache_u_cli_usage_error() {
(void)(({ const char* _ache_eprint_v = ache_u_cli_usage(); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(2LL));
}
void ache_u_cli_unknown(__attribute__((unused)) const char* ache_v_what, __attribute__((unused)) const char* ache_v_name) {
(void)(({ const char* _ache_eprint_v = ({ const char* _a1 = ache_v_what; const char* _a3 = ache_u_esc(ache_v_name); ache_concat(4, (const char*[]){"ache: unknown ", _a1, " ", _a3}); }); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_u_cli_usage_error());
}
bool ache_u_cli_is_flag(__attribute__((unused)) const char* ache_v_s) {
return ((ache_str_len(ache_v_s) > 0LL) && (ache_byte_at(ache_v_s, 0LL) == 45LL));
}
const char* ache_u_cli_normalize(__attribute__((unused)) const char* ache_v_p) {
const char* ache_v_s = ache_v_p; (void)ache_v_s;
while (((ache_str_len(ache_v_s) >= 2LL) && (strcmp(ache_slice(ache_v_s, 0LL, 2LL), "./") == 0))) {
(void)((ache_v_s = ({ const char* _a0 = ache_v_s; int64_t _a1 = 2LL; int64_t _a2 = ache_str_len(ache_v_s); ache_slice(_a0, _a1, _a2); })));
}
return ache_v_s;
}
const char* ache_u_cli_default_output(__attribute__((unused)) const char* ache_v_input) {
int64_t ache_v_start = 0LL; (void)ache_v_start;
int64_t ache_v_i = 0LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_str_len(ache_v_input); (_a0 < _a1); })) {
if ((ache_byte_at(ache_v_input, ache_v_i) == 47LL)) {
(void)((ache_v_start = ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL)))));
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
const char* ache_v_base = ({ const char* _a0 = ache_v_input; int64_t _a1 = ache_v_start; int64_t _a2 = ache_str_len(ache_v_input); ache_slice(_a0, _a1, _a2); }); (void)ache_v_base;
if ((strcmp(ache_v_base, ".ache") == 0)) {
return "a.out";
}
if (((ache_str_len(ache_v_base) > 5LL) && (strcmp(({ const char* _a0 = ache_v_base; int64_t _a1 = ((int64_t)((uint64_t)(ache_str_len(ache_v_base)) - (uint64_t)(5LL))); int64_t _a2 = ache_str_len(ache_v_base); ache_slice(_a0, _a1, _a2); }), ".ache") == 0))) {
const char* ache_v_stem = ({ const char* _a0 = ache_v_base; int64_t _a1 = 0LL; int64_t _a2 = ((int64_t)((uint64_t)(ache_str_len(ache_v_base)) - (uint64_t)(5LL))); ache_slice(_a0, _a1, _a2); }); (void)ache_v_stem;
if (((strcmp(ache_v_stem, ".") == 0) || (strcmp(ache_v_stem, "..") == 0))) {
return "a.out";
}
return ache_v_stem;
}
return ache_strcat(ache_v_base, ".out");
}
void ache_u_cli_remove(__attribute__((unused)) const char* ache_v_p) {
if (ache_remove_file(ache_v_p)) {
return;
}
}
void ache_u_cli_cannot_write(__attribute__((unused)) const char* ache_v_output, __attribute__((unused)) const char* ache_v_tmp) {
(void)(ache_u_cli_remove(ache_v_tmp));
(void)(({ const char* _ache_eprint_v = ache_strcat("ache: cannot write ", ache_u_esc(ache_v_output)); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(2LL));
}
const char* ache_u_cli_dir_prefix(__attribute__((unused)) const char* ache_v_p) {
int64_t ache_v_cut = 0LL; (void)ache_v_cut;
int64_t ache_v_i = 0LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_str_len(ache_v_p); (_a0 < _a1); })) {
if ((ache_byte_at(ache_v_p, ache_v_i) == 47LL)) {
(void)((ache_v_cut = ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL)))));
}
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
return ache_slice(ache_v_p, 0LL, ache_v_cut);
}
const char* ache_u_cli_tmp_candidate(__attribute__((unused)) const char* ache_v_output, __attribute__((unused)) int64_t ache_v_n) {
const char* ache_v_prefix = ache_u_cli_dir_prefix(ache_v_output); (void)ache_v_prefix;
const char* ache_v_cand = ache_strcat(ache_v_output, ".ache-tmp"); (void)ache_v_cand;
if ((({ int64_t _a0 = ache_str_len(ache_v_output); int64_t _a1 = ache_str_len(ache_v_prefix); ((int64_t)((uint64_t)(_a0) - (uint64_t)(_a1))); }) > 244LL)) {
(void)((ache_v_cand = ache_strcat(ache_v_prefix, ".ache-tmp")));
}
if ((ache_v_n > 0LL)) {
(void)((ache_v_cand = ({ const char* _a0 = ache_v_cand; const char* _a1 = ache_str(ache_v_n); ache_strcat(_a0, _a1); })));
}
return ache_v_cand;
}
void ache_u_cli_build(__attribute__((unused)) const char* ache_v_input, __attribute__((unused)) const char* ache_v_output) {
if (({ const char* _a0 = ache_u_cli_normalize(ache_v_input); const char* _a1 = ache_u_cli_normalize(ache_v_output); (strcmp(_a0, _a1) == 0); })) {
(void)(({ const char* _ache_eprint_v = "ache: output is the input file"; fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(2LL));
}
if ((((((strcmp(ache_v_output, "") == 0) || (strcmp(ache_v_output, "/dev/stdin") == 0)) || (strcmp(ache_v_output, "/dev/stdout") == 0)) || (strcmp(ache_v_output, "/dev/stderr") == 0)) || (ache_file_exists(ache_v_output) && (!ache_is_file(ache_v_output))))) {
(void)(({ const char* _ache_eprint_v = ache_strcat("ache: cannot write ", ache_u_esc(ache_v_output)); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(2LL));
}
if ((((!ache_is_file(ache_v_input)) || (!ache_file_readable(ache_v_input))) || (ache_file_size(ache_v_input) > 2097152LL))) {
(void)(({ const char* _ache_eprint_v = ache_strcat("ache: cannot read ", ache_u_esc(ache_v_input)); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(2LL));
}
const char* ache_v_src = ache_read_file(ache_v_input); (void)ache_v_src;
int64_t ache_v_src_len = ache_str_len(ache_v_src); (void)ache_v_src_len;
(void)(ache_u_lex_all(ache_v_src));
int64_t ache_v_prog = ache_u_parse_program(); (void)ache_v_prog;
(void)(ache_u_register_structs(ache_v_prog));
(void)(ache_u_check_program(ache_v_prog));
(void)(ache_u_lower_program(ache_v_prog));
if ((!ache_u_patch_labels())) {
(void)(ache_u_fail_native("label fixup"));
}
(void)(ache_u_build());
if ((((ache_is_file(ache_v_output) && ache_file_readable(ache_v_output)) && ({ int64_t _a0 = ache_file_size(ache_v_output); int64_t _a1 = ache_v_src_len; (_a0 == _a1); })) && ({ const char* _a0 = ache_read_file(ache_v_output); const char* _a1 = ache_v_src; (strcmp(_a0, _a1) == 0); }))) {
(void)(({ const char* _ache_eprint_v = "ache: output is the input file"; fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(2LL));
}
const char* ache_v_tmp = ""; (void)ache_v_tmp;
int64_t ache_v_n = 0LL; (void)ache_v_n;
int64_t ache_v_invisible = 0LL; (void)ache_v_invisible;
while ((((ache_v_n < 100LL) && (strcmp(ache_v_tmp, "") == 0)) && (ache_v_invisible < 16LL))) {
const char* ache_v_cand = ache_u_cli_tmp_candidate(ache_v_output, ache_v_n); (void)ache_v_cand;
(void)(({ int64_t _v = ache_v_n; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_n = _v; _v; }));
if ((({ const char* _a0 = ache_u_cli_normalize(ache_v_cand); const char* _a1 = ache_u_cli_normalize(ache_v_input); (strcmp(_a0, _a1) != 0); }) && (!ache_file_exists(ache_v_cand)))) {
if (ache_write_bytes(ache_v_cand, ache_v_bytes)) {
(void)((ache_v_tmp = ache_v_cand));
}
else if ((!ache_file_exists(ache_v_cand))) {
(void)(({ int64_t _v = ache_v_invisible; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_invisible = _v; _v; }));
}
}
}
if ((strcmp(ache_v_tmp, "") == 0)) {
(void)(({ const char* _ache_eprint_v = ache_strcat("ache: cannot write ", ache_u_esc(ache_v_output)); fflush(stdout); fprintf(stderr, "%s\n", _ache_eprint_v); }));
(void)(ache_exit(2LL));
}
if ((!ache_make_executable(ache_v_tmp))) {
(void)(ache_u_cli_cannot_write(ache_v_output, ache_v_tmp));
}
if ((!ache_rename_file(ache_v_tmp, ache_v_output))) {
(void)(ache_u_cli_cannot_write(ache_v_output, ache_v_tmp));
}
}
int ache_native_main(int argc, char** argv) { signal(SIGPIPE, SIG_IGN); signal(SIGXFSZ, SIG_IGN); ache_install_stack_guard(); ache_argc = argc; ache_argv = argv;
ache_v_tkind = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_ttext = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_tline = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_tcol = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_tp = 1LL;
ache_v_nkind = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_ntext = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_nchild = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_nnext = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_nlast = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_nflag = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_nline = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_ncol = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_parse_depth = 0LL;
ache_v_sym_name = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_sym_ty = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_sym_tname = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_sym_mut = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_sym_prev = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_nsyms = 0LL;
ache_v_g_name = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_g_ty = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_g_tname = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_g_mut = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_fn_name = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_fn_arity_tab = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_fn_ret = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_fn_ret_name = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_fn_params = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_fn_param_tnames = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_fn_param_start = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_st_name = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_st_arity = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_fld_name = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_fld_ty = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_fld_owner = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_fld_aux = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_var_name = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_var_ty = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_var_tag = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_fn_node = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_st_var_count = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_g_idx = ache_map_new();
ache_v_globals_visible = 0LL;
ache_v_fn_idx = ache_map_new();
ache_v_st_idx = ache_map_new();
ache_v_fld_idx = ache_map_new();
ache_v_fld_name_idx = ache_map_new();
ache_v_fld_owner_idx = ache_map_new();
ache_v_var_idx = ache_map_new();
ache_v_sym_idx = ache_map_new();
ache_v_node_ty_cache = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_node_ty_gen = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_infer_gen = 1LL;
ache_v_infer_gen_counter = 1LL;
ache_v_infer_epoch = 0LL;
ache_v_sym_saved_gen = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_sym_saved_epoch = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_check_node = -1LL;
ache_v_loop_depth = 0LL;
ache_v_range_ok = 0LL;
ache_v_cur_ret_ty = 5LL;
ache_v_cur_ret_name = "";
ache_v_check_depth = 0LL;
ache_v_reserved_idx = ache_map_new();
ache_v_init_current = 0LL;
ache_v_init_depth = 0LL;
ache_v_init_visited = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_init_nvisited = 0LL;
ache_v_init_scope = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_init_nscope = 0LL;
ache_v_init_frame_base = 0LL;
ache_v_bytes = ache_arr_of(0);
ache_v_code = ache_arr_of(0);
ache_v_labels = ache_arr_of(0);
ache_v_fix_pos = ache_arr_of(0);
ache_v_fix_label = ache_arr_of(0);
ache_v_fix_addend = ache_arr_of(0);
ache_v_label_error = false;
ache_v_rx_len = 0LL;
ache_v_data_page = 0LL;
ache_v_data_len = 0LL;
ache_v_bss_len = 0LL;
ache_v_rax = 0LL;
ache_v_rcx = 1LL;
ache_v_rdx = 2LL;
ache_v_rbx = 3LL;
ache_v_rsp = 4LL;
ache_v_rbp = 5LL;
ache_v_rsi = 6LL;
ache_v_rdi = 7LL;
ache_v_r8 = 8LL;
ache_v_r9 = 9LL;
ache_v_r10 = 10LL;
ache_v_r11 = 11LL;
ache_v_r12 = 12LL;
ache_v_r13 = 13LL;
ache_v_r14 = 14LL;
ache_v_r15 = 15LL;
ache_v_rt = ache_arr_of(0);
ache_v_rt_count = 151LL;
ache_v_rt_used = ache_arr_of(0);
ache_v_globals_native = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_global_k = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_global_mut = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_functions_native = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_fn_labels = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_fn_types = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_fn_counts = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_fn_param_at = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_param_kinds = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_cur_ret = 7LL;
ache_v_local_names = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_local_k = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_local_mut = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_local_slots = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_void_ok = 0LL;
ache_v_init_phase = 0LL;
ache_v_init_global = -1LL;
ache_v_local_next = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_local_buckets = ache_arr_of(0);
ache_v_live = 0LL;
ache_v_next_slot = 0LL;
ache_v_pool_words = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_pool_ids = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_fn_next = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_fn_buckets = ache_arr_of(0);
ache_v_glob_next = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_glob_buckets = ache_arr_of(0);
ache_v_loop_end = -1LL;
ache_v_loop_next = -1LL;
ache_v_runtime_needed = false;
ache_v_cc_decl_count = 0LL;
ache_v_struct_names = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_struct_field_at = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_struct_field_count = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_field_names = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_field_kinds = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_enum_names = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_enum_var_at = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_enum_var_count = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_var_names = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_var_kinds = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_copy_stack = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_copy_depth = 0LL;
ache_v_cycle_marks = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_struct_idx = ache_map_new();
ache_v_enum_idx = ache_map_new();
ache_v_field_idx = ache_map_new();
ache_v_variant_idx = ache_map_new();
ache_v_trap_texts = ache_arr_of(1, (int64_t)(uintptr_t)(""));
ache_v_trap_labels = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_ache_native_cc_pool = ache_arr_of(1, (int64_t)(uintptr_t)(0LL));
ache_v_ache_native_cc_sp = 0LL;
ache_v_ache_native_cc_out_exp = 0LL;
ache_v_float_runtime_chunks = ache_arr_of(41, (int64_t)(uintptr_t)("// Float runtime helpers, written in the native subset itself.\n// Values cross this boundary as raw binary64 bits in an int, so\n// no float operation is needed inside: parse, format and the\n// exact decimal conversions are integer work on bignum limbs.\n// The native compiler embeds this source and lowers it into\n// every program that touches a float builtin.\n//\n// Bignums are little-endian base 2^32 limbs carved from one\n// global pool array (the language has no array parameters yet):\n// a bignum is a pool offset, element 0 there is the limb\n// count, limbs follow. Slots are allocated stack-fashion.\n// Capacity per slot is generous: the widest intermediate is a\n// 1100-digit decimal scaled by 10^400, under 180 limbs.\n\nlet mut ache_native_rt_pool = [0]\nlet mut ache_native_rt_sp = 0\nlet mut ache_native_rt_out_exp = 0\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_alloc() -> int {\n    let base = ache_native_rt_sp * 262\n    ache_native_rt_sp += 1\n    while len(ache_native_rt_pool) <= base + 261 {\n        push(ache_native_rt_pool, 0)\n    }\n    ache_native_rt_pool[base] = 1\n    ache_native_rt_pool[base + 1] = 0\n    return base\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_free() {\n    ache_native_rt_sp -= 1\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_trim(a: int) {\n    let mut n = ache_native_rt_pool[a]\n    while n > 1 && ache_native_rt_pool[a + n] == 0 {\n        n -= 1\n    }\n    ache_native_rt_pool[a] = n\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_copy(dst: int, src: int) {\n    let mut i = 0\n    while i <= ache_native_rt_pool[src] {\n        ache_native_rt_pool[dst + i] = ache_native_rt_pool[src + i]\n        i += 1\n    }\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_set(a: int, v: int) {\n    ache_native_rt_pool[a + 1] = v & 4294967295\n    ache_native_rt_pool[a + 2] = (v >> 32) & 4294967295\n    ache_native_rt_pool[a] = 2\n    ache_native_rt_big_trim(a)\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_mul_small(a: int, m: int) {\n    let mut carry = 0\n    let mut i = 1\n    while i <= ache_native_rt_pool[a] {\n        let cur = ache_native_rt_pool[a + i] * m + carry\n        ache_native_rt_pool[a + i] = cur & 4294967295\n        carry = cur >> 32\n        i += 1\n    }\n    while carry > 0 {\n        ache_native_rt_pool[a] += 1\n        ache_native_rt_pool[a + ache_native_rt_pool[a]] =\n            carry & 4294967295\n        carry = carry >> 32\n    }\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_add_small(a: int, d: int) {\n    let mut carry = d\n    let mut i = 1\n    while carry > 0 {\n        if i > ache_native_rt_pool[a] {\n            ache_native_rt_pool[a] = i\n            ache_native_rt_pool[a + i] = 0\n        }\n        let cur = ache_native_rt_pool[a + i] + carry\n        ache_native_rt_pool[a + i] = cur & 4294967295\n        carry = cur >> 32\n        i += 1\n    }\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_mul_pow10(a: int, k: int) {\n    let mut e = k\n    while e >= 9 {\n        ache_native_rt_big_mul_small(a, 1000000000)\n        e -= 9\n    }\n    let mut m = 1\n    while e > 0 {\n        m *= 10\n        e -= 1\n    }\n    if m > 1 {\n        ache_native_rt_big_mul_small(a, m)\n    }\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_mul_pow5(a: int, k: int) {\n    let mut e = k\n    while e >= 13 {\n        ache_native_rt_big_mul_small(a, 1220703125)\n        e -= 13\n    }\n    let mut m = 1\n    while e > 0 {\n        m *= 5\n        e -= 1\n    }\n    if m > 1 {\n        ache_native_rt_big_mul_small(a, m)\n    }\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_bitlen(a: int) -> int {\n    let mut top = ache_native_rt_pool[a + ache_native_rt_pool[a]]\n    let mut bits = (ache_native_rt_pool[a] - 1) * 32\n    while top > 0 {\n        bits += 1\n        top = top >> 1\n    }\n    return bits\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_cmp(a: int, b: int) -> int {\n    if ache_native_rt_pool[a] != ache_native_rt_pool[b] {\n        if ache_native_rt_pool[a] < ache_native_rt_pool[b] {\n            return -1\n        }\n        return 1\n    }\n    let mut i = ache_native_rt_pool[a]\n    while i >= 1 {\n        if ache_native_rt_pool[a + i] != ache_native_rt_pool[b + i] {\n            if ache_native_rt_pool[a + i] < ache_native_rt_pool[b + i] {\n                return -1\n            }\n            return 1\n        }\n        i -= 1\n    }\n    return 0\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_sub(a: int, b: int) {\n    let mut borrow = 0\n    let mut i = 1\n    while i <= ache_native_rt_pool[a] {\n        let mut sub = borrow\n        if i <= ache_native_rt_pool[b] {\n            sub += ache_native_rt_pool[b + i]\n        }\n        let mut cur = ache_native_rt_pool[a + i] - sub\n        if cur < 0 {\n            cur += 4294967296\n            borrow = 1\n        } else {\n            borrow = 0\n        }\n        ache_native_rt_pool[a + i] = cur\n        i += 1\n    }\n    ache_native_rt_big_trim(a)\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_shl(a: int, k: int) {\n    if k <= 0 {\n        return\n    }\n    let limbs = k / 32\n    let bits = k % 32\n    let mut overflow = 0\n    if bits > 0 {\n        overflow = ache_native_rt_pool[a + ache_native_rt_pool[a]] >>\n                   (32 - bits)\n    }\n    let mut i = ache_native_rt_pool[a]\n    while i >= 1 {\n        let mut v = 0\n        if bits == 0 {\n            v = ache_native_rt_pool[a + i]\n        } else {\n            v = (ache_native_rt_pool[a + i] << bits) & 4294967295\n            if i > 1 {\n                v = v | (ache_native_rt_pool[a + i - 1] >> (32 - bits))\n            }\n        }\n        ache_native_rt_pool[a + i + limbs] = v\n        i -= 1\n    }\n    let mut j = 1\n    while j <= limbs {\n        ache_native_rt_pool[a + j] = 0\n        j += 1\n    }\n    ache_native_rt_pool[a] += limbs\n    if bits > 0 {\n        ache_native_rt_pool[a] += 1\n        ache_native_rt_pool[a + ache_native_rt_pool[a]] = overflow\n    }\n    ache_native_rt_big_trim(a)\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_divmod_small(a: int, d: int) -> int {\n    let mut rem = 0\n    let mut i = ache_native_rt_pool[a]\n    while i >= 1 {\n        let cur = rem * 4294967296 + ache_native_rt_pool[a + i]\n        ache_native_rt_pool[a + i] = cur / d\n        rem = cur % d\n        i -= 1\n    }\n    ache_native_rt_big_trim(a)\n    return rem\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_big_digits(a: int) -> string {\n    let work = ache_native_rt_big_alloc()\n    ache_native_rt_big_copy(work, a)\n    let mut parts = split(\"\", \",\")\n    while ache_native_rt_pool[work] > 1 ||\n          ache_native_rt_pool[work + 1] > 0 {\n        let chunk = ache_native_rt_big_divmod_small(work, 1000000000)\n        push(parts, str(chunk))\n    }\n    ache_native_rt_big_free()\n    if len(parts) == 0 {\n        return \"0\"\n    }\n    let mut out = parts[len(parts) - 1]\n    let mut i = len(parts) - 2\n    while i >= 0 {\n        let p = parts[i]\n        out += slice(\"000000000\", 0, 9 - len(p)) + p\n        i -= 1\n    }\n    return out\n}\n\n// Compare p against q * 2^e without destroying either.\n"), (int64_t)(uintptr_t)("fn ache_native_rt_cmp_scaled(p: int, q: int, e: int) -> int {\n    let tmp = ache_native_rt_big_alloc()\n    let mut r = 0\n    if e >= 0 {\n        ache_native_rt_big_copy(tmp, q)\n        ache_native_rt_big_shl(tmp, e)\n        r = ache_native_rt_big_cmp(p, tmp)\n    } else {\n        ache_native_rt_big_copy(tmp, p)\n        ache_native_rt_big_shl(tmp, -e)\n        r = ache_native_rt_big_cmp(tmp, q)\n    }\n    ache_native_rt_big_free()\n    return r\n}\n\n// Correctly rounded decimal to binary64. The value is\n// digits * 10^e10 with digits free of leading and trailing\n// zeros; sticky records nonzero digits dropped past the\n// 1100 kept, which only matters at an exact halfway point.\n// Returns raw bits.\n"), (int64_t)(uintptr_t)("fn ache_native_rt_parse_core(digits: string, e10: int, neg: bool,\n                             sticky: bool) -> int {\n    let mut sgn = 0\n    if neg {\n        sgn = -9223372036854775807 - 1\n    }\n    let dec_exp = len(digits) + e10\n    if dec_exp > 309 {\n        return sgn | 9218868437227405312\n    }\n    if dec_exp < -323 {\n        return sgn\n    }\n    let p = ache_native_rt_big_alloc()\n    let q = ache_native_rt_big_alloc()\n    let a = ache_native_rt_big_alloc()\n    let b = ache_native_rt_big_alloc()\n    let rem = ache_native_rt_big_alloc()\n    let rem2 = ache_native_rt_big_alloc()\n    let mut i = 0\n    while i < len(digits) {\n        ache_native_rt_big_mul_small(p, 10)\n        ache_native_rt_big_add_small(p, byte_at(digits, i) - 48)\n        i += 1\n    }\n    ache_native_rt_big_set(q, 1)\n    if e10 >= 0 {\n        ache_native_rt_big_mul_pow10(p, e10)\n    } else {\n        ache_native_rt_big_mul_pow10(q, -e10)\n    }\n    let mut e = ache_native_rt_big_bitlen(p) -\n                ache_native_rt_big_bitlen(q)\n    if ache_native_rt_cmp_scaled(p, q, e) < 0 {\n        e -= 1\n    }\n    let mut result = 0\n    if e > 1023 {\n        result = sgn | 9218868437227405312\n    } else {\n        let mut shift = -1074\n        if e >= -1022 {\n            shift = e - 52\n        }\n        ache_native_rt_big_copy(a, p)\n        ache_native_rt_big_copy(b, q)\n        if shift >= 0 {\n            ache_native_rt_big_shl(b, shift)\n        } else {\n            ache_native_rt_big_shl(a, -shift)\n        }\n        ache_native_rt_big_copy(rem, a)\n        let mut quot = 0\n        let mut bit = 54\n        while bit >= 0 {\n            let tmp = ache_native_rt_big_alloc()\n            ache_native_rt_big_copy(tmp, b)\n            ache_native_rt_big_shl(tmp, bit)\n            if ache_native_rt_big_cmp(rem, tmp) >= 0 {\n                ache_native_rt_big_sub(rem, tmp)\n                quot = quot | (1 << bit)\n            }\n            ache_native_rt_big_free()\n            bit -= 1\n        }\n        ache_native_rt_big_copy(rem2, rem)\n        ache_native_rt_big_shl(rem2, 1)\n        let c = ache_native_rt_big_cmp(rem2, b)\n        if c > 0 || (c == 0 && (sticky || quot % 2 == 1)) {\n            quot += 1\n        }\n        if e >= -1022 {\n            if quot == 9007199254740992 {\n                quot = quot >> 1\n                e += 1\n            }\n            if e > 1023 {\n                result = sgn | 9218868437227405312\n            } else {\n                result = sgn | ((e + 1023) << 52) |\n                         (quot - 4503599627370496)\n            }\n        } else {\n            result = sgn | quot\n        }\n    }\n    ache_native_rt_big_free()\n    ache_native_rt_big_free()\n    ache_native_rt_big_free()\n    ache_native_rt_big_free()\n    ache_native_rt_big_free()\n    ache_native_rt_big_free()\n    return result\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_is_space(c: int) -> bool {\n    return c == 32 || c == 9 || c == 10 || c == 13\n}\n\n// parse_float: same grammar and answers as the C backend.\n// Anything outside the grammar is a quiet NaN, never a trap.\n"), (int64_t)(uintptr_t)("fn ache_native_rt_parse_float(s: string) -> int {\n    let nan_bits = 9221120237041090560\n    let n = len(s)\n    let mut lo = 0\n    let mut hi = n\n    while lo < hi && ache_native_rt_is_space(byte_at(s, lo)) {\n        lo += 1\n    }\n    while hi > lo && ache_native_rt_is_space(byte_at(s, hi - 1)) {\n        hi -= 1\n    }\n    let body = slice(s, lo, hi)\n    if body == \"inf\" || body == \"+inf\" {\n        return 9218868437227405312\n    }\n    if body == \"-inf\" {\n        return -4503599627370496\n    }\n    if body == \"nan\" {\n        return nan_bits\n    }\n    let mut i = lo\n    let mut neg = false\n    if i < hi && (byte_at(s, i) == 43 || byte_at(s, i) == 45) {\n        neg = byte_at(s, i) == 45\n        i += 1\n    }\n    // Keep only the first 1100 significant digits; count the\n    // rest for the exponent and the sticky bit, so a megabyte\n    // of digits costs linear time, not quadratic copying.\n    let mut digits = \"\"\n    let mut frac = 0\n    let mut seen_dot = false\n    let mut ndig = 0\n    let mut sig_total = 0\n    let mut sticky = false\n    while i < hi {\n        let c = byte_at(s, i)\n        if c >= 48 && c <= 57 {\n            ndig += 1\n            if seen_dot {\n                frac += 1\n            }\n            if sig_total > 0 || c != 48 {\n                sig_total += 1\n                if len(digits) < 1100 {\n                    digits += chr(c)\n                } else if c != 48 {\n                    sticky = true\n                }\n            }\n            i += 1\n        } else if c == 46 && !seen_dot {\n            seen_dot = true\n            i += 1\n        } else {\n            break\n        }\n    }\n    if ndig == 0 {\n        return nan_bits\n    }\n    let mut exp10 = -frac\n    if i < hi && (byte_at(s, i) == 101 || byte_at(s, i) == 69) {\n        i += 1\n        let mut eneg = false\n        if i < hi && (byte_at(s, i) == 43 || byte_at(s, i) == 45) {\n            eneg = byte_at(s, i) == 45\n            i += 1\n        }\n        let mut edig = 0\n        let mut ev = 0\n        while i < hi && byte_at(s, i) >= 48 && byte_at(s, i) <= 57 {\n            if ev < 100000 {\n                ev = ev * 10 + byte_at(s, i) - 48\n            }\n            edig += 1\n            i += 1\n        }\n        if edig == 0 {\n            return nan_bits\n        }\n        if eneg {\n            exp10 -= ev\n        } else {\n            exp10 += ev\n        }\n    }\n    if i != hi {\n        return nan_bits\n    }\n    // An all-zero mantissa is signed zero whatever the\n    // exponent says. Dropped significant digits past the\n    // 1100 kept fold into the exponent plus the sticky bit.\n    if sig_total == 0 {\n        if neg {\n            return -9223372036854775807 - 1\n        }\n        return 0\n    }\n    exp10 += sig_total - len(digits)\n    let mut end = len(digits)\n    while end > 1 && byte_at(digits, end - 1) == 48 {\n        end -= 1\n        exp10 += 1\n    }\n    digits = slice(digits, 0, end)\n    return ache_native_rt_parse_core(digits, exp10, neg, sticky)\n}\n\n// Exact decimal digits of a finite nonzero magnitude; the\n// decimal exponent (value = 0.digits * 10^exp, first digit\n// nonzero) is left in ache_native_rt_out_exp.\n"), (int64_t)(uintptr_t)("fn ache_native_rt_parse_float_or(s: string, dflt: int) -> int {\n    let n = len(s)\n    let mut lo = 0\n    let mut hi = n\n    while lo < hi && ache_native_rt_is_space(byte_at(s, lo)) {\n        lo += 1\n    }\n    while hi > lo && ache_native_rt_is_space(byte_at(s, hi - 1)) {\n        hi -= 1\n    }\n    let body = slice(s, lo, hi)\n    if body == \"inf\" || body == \"+inf\" || body == \"-inf\" ||\n       body == \"nan\" {\n        return ache_native_rt_parse_float(s)\n    }\n    let mut i = lo\n    if i < hi && (byte_at(s, i) == 43 || byte_at(s, i) == 45) {\n        i += 1\n    }\n    let mut ndig = 0\n    while i < hi && byte_at(s, i) >= 48 && byte_at(s, i) <= 57 {\n        i += 1\n        ndig += 1\n    }\n    if i < hi && byte_at(s, i) == 46 {\n        i += 1\n        while i < hi && byte_at(s, i) >= 48 && byte_at(s, i) <= 57 {\n            i += 1\n            ndig += 1\n        }\n    }\n    if ndig == 0 {\n        return dflt\n    }\n    if i < hi && (byte_at(s, i) == 101 || byte_at(s, i) == 69) {\n        i += 1\n        if i < hi && (byte_at(s, i) == 43 || byte_at(s, i) == 45) {\n            i += 1\n        }\n        let mut edig = 0\n        while i < hi && byte_at(s, i) >= 48 && byte_at(s, i) <= 57 {\n            i += 1\n            edig += 1\n        }\n        if edig == 0 {\n            return dflt\n        }\n    }\n    if i != hi {\n        return dflt\n    }\n    return ache_native_rt_parse_float(s)\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_exact_digits(bits: int) -> string {\n    let exp = (bits >> 52) & 2047\n    let frac = bits & 4503599627370495\n    let big = ache_native_rt_big_alloc()\n    let mut digits = \"\"\n    if exp == 0 {\n        ache_native_rt_big_set(big, frac)\n        ache_native_rt_big_mul_pow5(big, 1074)\n        digits = ache_native_rt_big_digits(big)\n        ache_native_rt_out_exp = len(digits) - 1074\n    } else {\n        ache_native_rt_big_set(big, frac | 4503599627370496)\n        let e = exp - 1023 - 52\n        if e >= 0 {\n            ache_native_rt_big_shl(big, e)\n            digits = ache_native_rt_big_digits(big)\n            ache_native_rt_out_exp = len(digits)\n        } else {\n            ache_native_rt_big_mul_pow5(big, -e)\n            digits = ache_native_rt_big_digits(big)\n            ache_native_rt_out_exp = len(digits) + e\n        }\n    }\n    ache_native_rt_big_free()\n    return digits\n}\n\n// Round exact digits to p significant digits, nearest, ties to\n// even (the printf %.*e choice). Returns exactly p digits;\n// the possibly bumped decimal exponent is left in\n// ache_native_rt_out_exp.\n"), (int64_t)(uintptr_t)("fn ache_native_rt_round_digits(digits: string, dec_exp: int,\n                               p: int) -> string {\n    ache_native_rt_out_exp = dec_exp\n    if len(digits) <= p {\n        let mut r = digits\n        while len(r) < p {\n            r += \"0\"\n        }\n        return r\n    }\n    let kept = slice(digits, 0, p)\n    let first = byte_at(digits, p) - 48\n    let mut rest_nonzero = false\n    let mut i = p + 1\n    while i < len(digits) {\n        if byte_at(digits, i) != 48 {\n            rest_nonzero = true\n        }\n        i += 1\n    }\n    let mut up = false\n    if first > 5 || (first == 5 && rest_nonzero) {\n        up = true\n    } else if first == 5 && (byte_at(kept, p - 1) - 48) % 2 == 1 {\n        up = true\n    }\n    if !up {\n        return kept\n    }\n    let mut chars = split(\"\", \",\")\n    let mut t = 0\n    while t < p {\n        push(chars, slice(kept, t, t + 1))\n        t += 1\n    }\n    let mut j = p - 1\n    let mut carry = 1\n    while j >= 0 && carry > 0 {\n        let d = byte_at(kept, j) - 48 + carry\n        if d == 10 {\n            chars[j] = \"0\"\n        } else {\n            chars[j] = chr(48 + d)\n            carry = 0\n        }\n        j -= 1\n    }\n    if carry > 0 {\n        ache_native_rt_out_exp = dec_exp + 1\n        let mut r = \"1\"\n        let mut u = 1\n        while u < p {\n            r += \"0\"\n            u += 1\n        }\n        return r\n    }\n    return join(chars, \"\")\n}\n\n// Candidate digits one last-digit step away, mirroring the C\n// backend neighbour search; exponent via ache_native_rt_out_exp.\n"), (int64_t)(uintptr_t)("fn ache_native_rt_step_digits(digits: string, dec_exp: int,\n                              step: int) -> string {\n    let p = len(digits)\n    let mut chars = split(\"\", \",\")\n    let mut t = 0\n    while t < p {\n        push(chars, slice(digits, t, t + 1))\n        t += 1\n    }\n    ache_native_rt_out_exp = dec_exp\n    if step > 0 {\n        let mut j = p - 1\n        let mut carry = 1\n        while j >= 0 && carry > 0 {\n            let d = byte_at(digits, j) - 48 + carry\n            if d == 10 {\n                chars[j] = \"0\"\n            } else {\n                chars[j] = chr(48 + d)\n                carry = 0\n            }\n            j -= 1\n        }\n        if carry > 0 {\n            ache_native_rt_out_exp = dec_exp + 1\n            let mut r = \"1\"\n            let mut u = 1\n            while u < p {\n                r += \"0\"\n                u += 1\n            }\n            return r\n        }\n        return join(chars, \"\")\n    }\n    let mut j = p - 1\n    let mut borrow = 1\n    while j >= 0 && borrow > 0 {\n        let d = byte_at(digits, j) - 48 - borrow\n        if d < 0 {\n            chars[j] = \"9\"\n        } else {\n            chars[j] = chr(48 + d)\n            borrow = 0\n        }\n        j -= 1\n    }\n    if byte_at(chars[0], 0) == 48 {\n        // 1000.. - 1 = 0999..: renormalize to 999.. at one\n        // lower exponent, padded back to p digits.\n        ache_native_rt_out_exp = dec_exp - 1\n        let mut r = slice(join(chars, \"\"), 1, p)\n        r += \"0\"\n        return r\n    }\n    return join(chars, \"\")\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_strip_zeros(digits: string) -> string {\n    let mut end = len(digits)\n    while end > 1 && byte_at(digits, end - 1) == 48 {\n        end -= 1\n    }\n    return slice(digits, 0, end)\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_zeros(n: int) -> string {\n    let mut r = \"\"\n    let mut i = 0\n    while i < n {\n        r += \"0\"\n        i += 1\n    }\n    return r\n}\n\n// str_float formatting of chosen shortest digits.\n"), (int64_t)(uintptr_t)("fn ache_native_rt_format_short(digits_in: string, dec_exp: int,\n                               neg: bool) -> string {\n    let digits = ache_native_rt_strip_zeros(digits_in)\n    let nd = len(digits)\n    let mut e = dec_exp - 1\n    let mut out = \"\"\n    if neg {\n        out = \"-\"\n    }\n    if e >= -4 && e < 16 {\n        if e >= nd - 1 {\n            out += digits + ache_native_rt_zeros(e - (nd - 1)) + \".0\"\n        } else if e >= 0 {\n            out += slice(digits, 0, e + 1) + \".\" +\n                   slice(digits, e + 1, nd)\n        } else {\n            out += \"0.\" + ache_native_rt_zeros(-e - 1) + digits\n        }\n        return out\n    }\n    out += slice(digits, 0, 1)\n    if nd > 1 {\n        out += \".\" + slice(digits, 1, nd)\n    }\n    if e >= 0 {\n        out += \"e+\"\n    } else {\n        out += \"e-\"\n        e = -e\n    }\n    if e < 10 {\n        out += \"0\"\n    }\n    out += str(e)\n    return out\n}\n\n// printf %g formatting of digits already rounded to 6 places.\n"), (int64_t)(uintptr_t)("fn ache_native_rt_format_g(digits_in: string, dec_exp: int,\n                           neg: bool) -> string {\n    let digits = ache_native_rt_strip_zeros(digits_in)\n    let nd = len(digits)\n    let mut e = dec_exp - 1\n    let mut out = \"\"\n    if neg {\n        out = \"-\"\n    }\n    if e < -4 || e >= 6 {\n        out += slice(digits, 0, 1)\n        if nd > 1 {\n            out += \".\" + slice(digits, 1, nd)\n        }\n        if e >= 0 {\n            out += \"e+\"\n        } else {\n            out += \"e-\"\n            e = -e\n        }\n        if e < 10 {\n            out += \"0\"\n        }\n        out += str(e)\n        return out\n    }\n    if e >= nd - 1 {\n        out += digits + ache_native_rt_zeros(e - (nd - 1))\n    } else if e >= 0 {\n        out += slice(digits, 0, e + 1) + \".\" + slice(digits, e + 1, nd)\n    } else {\n        out += \"0.\" + ache_native_rt_zeros(-e - 1) + digits\n    }\n    return out\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_str_float(bits: int) -> string {\n    let neg = bits < 0\n    let exp = (bits >> 52) & 2047\n    let frac = bits & 4503599627370495\n    if exp == 2047 {\n        if frac != 0 {\n            return \"nan\"\n        }\n        if neg {\n            return \"-inf\"\n        }\n        return \"inf\"\n    }\n    if exp == 0 && frac == 0 {\n        if neg {\n            return \"-0.0\"\n        }\n        return \"0.0\"\n    }\n    let mag = bits & 9223372036854775807\n    let exact = ache_native_rt_exact_digits(mag)\n    let dec_exp = ache_native_rt_out_exp\n    let mut p = 1\n    while p <= 17 {\n        let cand = ache_native_rt_round_digits(exact, dec_exp, p)\n        let cand_exp = ache_native_rt_out_exp\n        let stripped = ache_native_rt_strip_zeros(cand)\n        let back = ache_native_rt_parse_core(\n            stripped, cand_exp - len(stripped), false, false)\n        if back == mag {\n            return ache_native_rt_format_short(cand, cand_exp, neg)\n        }\n        let mut step = -1\n        while step <= 1 {\n            let alt = ache_native_rt_step_digits(cand, cand_exp, step)\n            let alt_exp = ache_native_rt_out_exp\n            let alt_stripped = ache_native_rt_strip_zeros(alt)\n            let back2 = ache_native_rt_parse_core(\n                alt_stripped, alt_exp - len(alt_stripped), false, false)\n            if back2 == mag {\n                return ache_native_rt_format_short(alt, alt_exp, neg)\n            }\n            step += 2\n        }\n        p += 1\n    }\n    // 17 digits always round-trip; reaching here is a bug, but\n    // still answer with the 17-digit form rather than trapping.\n    let cand = ache_native_rt_round_digits(exact, dec_exp, 17)\n    return ache_native_rt_format_short(cand, ache_native_rt_out_exp,\n                                       neg)\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_print_float(bits: int) -> string {\n    return ache_native_rt_str_float(bits)\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_is_nan(bits: int) -> bool {\n    return ((bits >> 52) & 2047) == 2047 &&\n           (bits & 4503599627370495) != 0\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_is_inf(bits: int) -> bool {\n    return ((bits >> 52) & 2047) == 2047 &&\n           (bits & 4503599627370495) == 0\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_is_finite(bits: int) -> bool {\n    return ((bits >> 52) & 2047) != 2047\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_abs_float(bits: int) -> int {\n    if ache_native_rt_is_nan(bits) {\n        return bits\n    }\n    return bits & 9223372036854775807\n}\n\n// Ordered compare of two non-NaN magnitudes with signs:\n// -1, 0 or 1 as a < b, a == b (zeros equal), a > b.\n"), (int64_t)(uintptr_t)("fn ache_native_rt_float_cmp(a: int, b: int) -> int {\n    let amag = a & 9223372036854775807\n    let bmag = b & 9223372036854775807\n    if amag == 0 && bmag == 0 {\n        return 0\n    }\n    if a < 0 && b >= 0 {\n        return -1\n    }\n    if a >= 0 && b < 0 {\n        return 1\n    }\n    if amag == bmag {\n        return 0\n    }\n    if a < 0 {\n        if amag > bmag {\n            return -1\n        }\n        return 1\n    }\n    if amag < bmag {\n        return -1\n    }\n    return 1\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_min_float(a: int, b: int) -> int {\n    if ache_native_rt_is_nan(a) {\n        return a\n    }\n    if ache_native_rt_is_nan(b) {\n        return b\n    }\n    let c = ache_native_rt_float_cmp(a, b)\n    if c < 0 {\n        return a\n    }\n    if c > 0 {\n        return b\n    }\n    // Equal: -0.0 is the minimum of the two zeros.\n    if a < 0 || b < 0 {\n        return -9223372036854775807 - 1\n    }\n    return a\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_max_float(a: int, b: int) -> int {\n    if ache_native_rt_is_nan(a) {\n        return a\n    }\n    if ache_native_rt_is_nan(b) {\n        return b\n    }\n    let c = ache_native_rt_float_cmp(a, b)\n    if c > 0 {\n        return a\n    }\n    if c < 0 {\n        return b\n    }\n    if a >= 0 || b >= 0 {\n        return 0\n    }\n    return a\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_floor_float(bits: int) -> int {\n    let exp = (bits >> 52) & 2047\n    let frac = bits & 4503599627370495\n    if exp == 2047 || exp >= 1075 || (exp == 0 && frac == 0) {\n        return bits\n    }\n    if exp < 1023 {\n        if bits < 0 {\n            return -4616189618054758400\n        }\n        return 0\n    }\n    let shift = 1075 - exp\n    let mask = (1 << shift) - 1\n    let mag = bits & 9223372036854775807\n    let truncated = mag & (0 - mask - 1)\n    if bits < 0 && (frac & mask) != 0 {\n        return (truncated + (1 << shift)) |\n               (-9223372036854775807 - 1)\n    }\n    return (bits & (-9223372036854775807 - 1)) | truncated\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_ceil_float(bits: int) -> int {\n    let exp = (bits >> 52) & 2047\n    let frac = bits & 4503599627370495\n    if exp == 2047 || exp >= 1075 || (exp == 0 && frac == 0) {\n        return bits\n    }\n    if exp < 1023 {\n        if bits < 0 {\n            return -9223372036854775807 - 1\n        }\n        return 4607182418800017408\n    }\n    let shift = 1075 - exp\n    let mask = (1 << shift) - 1\n    let mag = bits & 9223372036854775807\n    let truncated = mag & (0 - mask - 1)\n    if bits >= 0 && (frac & mask) != 0 {\n        return truncated + (1 << shift)\n    }\n    return (bits & (-9223372036854775807 - 1)) | truncated\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_trunc_float(bits: int) -> int {\n    if bits < 0 {\n        return ache_native_rt_ceil_float(bits)\n    }\n    return ache_native_rt_floor_float(bits)\n}\n\n"), (int64_t)(uintptr_t)("fn ache_native_rt_round_float(bits: int) -> int {\n    let exp = (bits >> 52) & 2047\n    let frac = bits & 4503599627370495\n    if exp == 2047 || exp >= 1075 || (exp == 0 && frac == 0) {\n        return bits\n    }\n    let sgn = bits & (-9223372036854775807 - 1)\n    if exp < 1022 {\n        return sgn\n    }\n    if exp == 1022 {\n        return sgn | 4607182418800017408\n    }\n    let shift = 1075 - exp\n    let mask = (1 << shift) - 1\n    let mag = bits & 9223372036854775807\n    let truncated = mag & (0 - mask - 1)\n    if (frac & mask) >= (1 << (shift - 1)) {\n        return sgn | (truncated + (1 << shift))\n    }\n    return sgn | truncated\n}\n"));
ache_v_top_names = ache_map_new();
{
if ((ache_arg_count() < 2LL)) {
(void)(ache_u_cli_usage_error());
}
const char* ache_v_cmd = ache_arg(1LL); (void)ache_v_cmd;
if (((strcmp(ache_v_cmd, "--version") == 0) || (strcmp(ache_v_cmd, "-V") == 0))) {
if ((ache_arg_count() != 2LL)) {
(void)(ache_u_cli_usage_error());
}
(void)(puts("ache 0.1.0-dev"));
return ache_finish();
}
if (((strcmp(ache_v_cmd, "--help") == 0) || (strcmp(ache_v_cmd, "-h") == 0))) {
if ((ache_arg_count() != 2LL)) {
(void)(ache_u_cli_usage_error());
}
(void)(puts(ache_u_cli_usage()));
return ache_finish();
}
if ((strcmp(ache_v_cmd, "build") != 0)) {
if (ache_u_cli_is_flag(ache_v_cmd)) {
(void)(ache_u_cli_unknown("flag", ache_v_cmd));
}
(void)(ache_u_cli_unknown("command", ache_v_cmd));
}
const char* ache_v_input = ""; (void)ache_v_input;
const char* ache_v_output = ""; (void)ache_v_output;
bool ache_v_have_input = false; (void)ache_v_have_input;
bool ache_v_have_output = false; (void)ache_v_have_output;
int64_t ache_v_i = 2LL; (void)ache_v_i;
while (({ int64_t _a0 = ache_v_i; int64_t _a1 = ache_arg_count(); (_a0 < _a1); })) {
const char* ache_v_a = ache_arg(ache_v_i); (void)ache_v_a;
if ((strcmp(ache_v_a, "-o") == 0)) {
if (ache_v_have_output) {
(void)(ache_u_cli_usage_error());
}
if (({ int64_t _a0 = ((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL))); int64_t _a1 = ache_arg_count(); (_a0 >= _a1); })) {
(void)(ache_u_cli_usage_error());
}
(void)((ache_v_output = ache_arg(((int64_t)((uint64_t)(ache_v_i) + (uint64_t)(1LL))))));
(void)((ache_v_have_output = true));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(2LL)); ache_v_i = _v; _v; }));
}
else if (ache_u_cli_is_flag(ache_v_a)) {
(void)(ache_u_cli_unknown("flag", ache_v_a));
}
else {
if (ache_v_have_input) {
(void)(ache_u_cli_usage_error());
}
(void)((ache_v_input = ache_v_a));
(void)((ache_v_have_input = true));
(void)(({ int64_t _v = ache_v_i; _v = (int64_t)((uint64_t)(_v) + (uint64_t)(1LL)); ache_v_i = _v; _v; }));
}
}
if ((!ache_v_have_input)) {
(void)(ache_u_cli_usage_error());
}
if ((!ache_v_have_output)) {
(void)((ache_v_output = ache_u_cli_default_output(ache_v_input)));
}
(void)(ache_u_cli_build(ache_v_input, ache_v_output));
}
return ache_finish(); }
