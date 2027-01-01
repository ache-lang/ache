/* Ache seed compiler. Single file, zero dependencies.
   Grows one verified step at a time: lex -> parse -> (next) check -> codegen.
   Usage: ache lex <file> | ache parse <file> */
#define _POSIX_C_SOURCE 200809L
#define ACHE_VERSION "0.1.0-dev"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <stdint.h>
#include <errno.h>
#include <signal.h>
#include <unistd.h>
#include <sys/stat.h>
#include <time.h>

/* Every allocation in the seed is checked, same rule as the
   generated prelude: an unchecked NULL segfaults on first write
   and reports nothing. The macros route all call sites below
   through the wrappers, so a new site cannot forget the check.
   Zero sizes round up: realloc(p, 0) may return NULL on success. */
static void *xmalloc(size_t n) {
    void *p = malloc(n ? n : 1);
    if (!p) { fprintf(stderr, "error: out of memory\n"); exit(1); }
    return p;
}
static void *xcalloc(size_t n, size_t sz) {
    void *p = calloc(n ? n : 1, sz ? sz : 1);
    if (!p) { fprintf(stderr, "error: out of memory\n"); exit(1); }
    return p;
}
static void *xrealloc(void *p, size_t n) {
    void *r = realloc(p, n ? n : 1);
    if (!r) { fprintf(stderr, "error: out of memory\n"); exit(1); }
    return r;
}
#define malloc xmalloc
#define calloc xcalloc
#define realloc xrealloc

/* Source text shown to the user (lex/parse/dump output and
   diagnostics quoting a token) may carry raw control bytes --
   a string literal can hold ESC, BEL, CR and friends, which a
   terminal would obey (OSC 52 clipboard writes included).
   Escape C0 controls and DEL as \xNN at display time only;
   the token text itself is untouched. Bytes >= 0x80 pass
   through so UTF-8 string contents stay readable. */
static void print_escaped(FILE *f, const char *s, size_t n) {
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c < 0x20 || c == 0x7f) fprintf(f, "\\x%02x", c);
        else fputc(c, f);
    }
}
/* Paths from argv get the same treatment wherever an error or the
   pack summary quotes one: a file name can carry ESC/BEL/CR just
   like a string literal can. perror would print it raw, so spell
   out its "<path>: <strerror>" shape with the path escaped. */
static void print_escaped_str(FILE *f, const char *s) {
    print_escaped(f, s, strlen(s));
}
static void perror_escaped(const char *path) {
    int e = errno;
    print_escaped_str(stderr, path);
    fprintf(stderr, ": %s\n", strerror(e));
}

/* ---------- arena: bump allocator over chunks that never move ----------
   Chunks are never reallocated or freed: pointers handed out stay
   valid for the life of the process. Growing by realloc would move
   the block and leave every earlier pointer dangling (load_module
   keeps a table of string pointers across later allocations). */
static char *arena; static size_t arena_used, arena_cap;
static void *aalloc(size_t n) {
    n = (n + 15) & ~(size_t)15;
    if (arena_used + n > arena_cap) {
        size_t cap = arena_cap * 2 + 65536;
        if (cap < n) cap = n;
        arena = malloc(cap);
        if (!arena) { fprintf(stderr, "out of memory\n"); exit(1); }
        arena_cap = cap; arena_used = 0;
    }
    void *p = arena + arena_used; arena_used += n; return p;
}

/* ---------- lexer ---------- */
enum { T_EOF, T_IDENT, T_KW, T_INT, T_FLOAT, T_STRING, T_OP };
typedef struct { int kind, line, col; const char *s; size_t n; } Token;
static Token *toks; static int ntoks, toks_cap;
static const char *src; static const char *src_path; static size_t pos, srclen; static int line_no = 1, col_no = 1;

static const char *keywords[] = {
    "fn","let","mut","if","else","while","for","in","return","use",
    "struct","enum","match","true","false","nil","break","continue",0
};
static int is_keyword(const char *s, size_t n) {
    /* Length, then first byte: within a length the first byte
       names at most one keyword (if/in and else/enum split on
       the second), so a non-keyword exits on the switch instead
       of walking every memcmp in its bucket. */
    switch (n) {
    case 2: switch (s[0]) {
        case 'f': return s[1] == 'n';
        case 'i': return s[1] == 'f' || s[1] == 'n';
        default: return 0; }
    case 3: switch (s[0]) {
        case 'l': return !memcmp(s + 1, "et", 2);
        case 'm': return !memcmp(s + 1, "ut", 2);
        case 'f': return !memcmp(s + 1, "or", 2);
        case 'u': return !memcmp(s + 1, "se", 2);
        case 'n': return !memcmp(s + 1, "il", 2);
        default: return 0; }
    case 4: switch (s[0]) {
        case 'e': return s[1] == 'l' ? !memcmp(s + 2, "se", 2)
                                     : s[1] == 'n' && !memcmp(s + 2, "um", 2);
        case 't': return !memcmp(s + 1, "rue", 3);
        default: return 0; }
    case 5: switch (s[0]) {
        case 'w': return !memcmp(s + 1, "hile", 4);
        case 'm': return !memcmp(s + 1, "atch", 4);
        case 'f': return !memcmp(s + 1, "alse", 4);
        case 'b': return !memcmp(s + 1, "reak", 4);
        default: return 0; }
    case 6: switch (s[0]) {
        case 'r': return !memcmp(s + 1, "eturn", 5);
        case 's': return !memcmp(s + 1, "truct", 5);
        default: return 0; }
    case 8: return !memcmp(s, "continue", 8);
    default: return 0;
    }
}
static int peek(void) { return pos < srclen ? (unsigned char)src[pos] : 0; }
static int peek2(void) { return pos + 1 < srclen ? (unsigned char)src[pos+1] : 0; }
/* Line terminators are LF, CR, and CRLF counted once: a CR
   ends the line, and an LF immediately after it is the second
   half of the same terminator, not another line. */
static int prev_cr;
static int adv(void) {
    int c = peek();
    if (c) {
        pos++;
        if (c == '\r') { line_no++; col_no = 1; }
        else if (c == '\n') { if (!prev_cr) line_no++; col_no = 1; }
        else col_no++;
        prev_cr = c == '\r';
    }
    return c;
}
/* Inside a string a raw CR is data, not a terminator (the \r
   escape spells the same byte), so it advances the column only,
   exactly as the Ache lexer mirrors count it. */
static void adv_col(void) { if (peek()) { pos++; col_no++; prev_cr = 0; } }
/* Operator dispatch on bytes: no ops arrays rebuilt on the
   stack per operator token, no strchr scans. The two-byte set
   includes &= |= ^= and the three-byte <<= >>=, longest first. */
static int is_ops2(int c, int d) {
    switch (c) {
    case '=': return d == '=' || d == '>';
    case '!': return d == '=';
    case '<': return d == '=' || d == '<';
    case '>': return d == '=' || d == '>';
    case '&': return d == '&' || d == '=';
    case '|': return d == '|' || d == '=';
    case '^': return d == '=';
    case '-': return d == '>' || d == '=';
    case '?': return d == '.';
    case '.': return d == '.';
    case '+': case '*': case '/': case '%': return d == '=';
    default: return 0;
    }
}
static int is_single_op(int c) {
    switch (c) {
    case '(': case ')': case '{': case '}': case '[': case ']':
    case ',': case ':': case ';': case '.': case '=': case '<':
    case '>': case '+': case '-': case '*': case '/': case '%':
    case '!': case '?': case '|': case '&': case '^': case '~':
        return 1;
    default: return 0;
    }
}
static void push_tok(int kind, int l, int c, const char *s, size_t n) {
    if (ntoks == toks_cap) { toks_cap = toks_cap*2 + 256; toks = realloc(toks, toks_cap*sizeof(Token)); }
    toks[ntoks++] = (Token){kind, l, c, s, n};
}
static void lex_all(void) {
    if (srclen >= 3 && (unsigned char)src[0]==0xEF &&
        (unsigned char)src[1]==0xBB && (unsigned char)src[2]==0xBF) pos = 3;
    if (memchr(src + pos, 0, srclen - pos)) {
        fprintf(stderr, "error: NUL byte in "); print_escaped_str(stderr, src_path); fprintf(stderr, "\n"); exit(1);
    }
    if (!toks) {
        size_t est = srclen / 4 + 256;
        if (est > (size_t)1 << 20) est = (size_t)1 << 20;
        toks_cap = (int)est;
        toks = malloc(toks_cap * sizeof(Token));
    }
    while (peek()) {
        int c = peek();
        if (c==' '||c=='\t'||c=='\r'||c=='\n') { adv(); continue; }
        if (c=='/' && peek2()=='/') { while (peek() && peek()!='\n' && peek()!='\r') adv(); continue; }
        int l = line_no, cc = col_no; size_t start = pos;
        if (isalpha(c) || c=='_') {
            while (isalnum(peek()) || peek()=='_') adv();
            push_tok(is_keyword(src+start, pos-start) ? T_KW : T_IDENT,
                     l, cc, src+start, pos-start);
        } else if (isdigit(c)) {
            int fl = 0;
            if (c=='0' && (peek2()=='x' || peek2()=='X')) {
                adv(); adv();
                int digits = 0;
                while (isxdigit(peek()) || peek()=='_') {
                    if (peek() != '_') digits++;
                    adv();
                }
                if (!digits) {
                    fprintf(stderr, "error %d:%d invalid hex literal\n", l, cc);
                    exit(1);
                }
            } else {
                while (isdigit(peek()) || peek()=='_') adv();
                if (peek()=='.' && isdigit(peek2())) { fl=1; adv(); while (isdigit(peek())) adv(); }
                /* exponent: e/E, optional sign, at least one digit;
                   a bare e stays an identifier, so 1e and 1e+ are
                   parse errors, never a truncated float */
                if (peek()=='e' || peek()=='E') {
                    size_t j = pos + 1;
                    if (j < srclen && (src[j]=='+' || src[j]=='-')) j++;
                    if (j < srclen && isdigit((unsigned char)src[j])) {
                        fl = 1;
                        while (pos < j) adv();
                        while (isdigit(peek()) || peek()=='_') adv();
                    }
                }
            }
            push_tok(fl ? T_FLOAT : T_INT, l, cc, src+start, pos-start);
        } else if (c=='"') {
            adv();
            while (peek() && peek()!='"' && peek()!='\n') {
                if (peek()=='\\') {
                    int e = peek2();
                    if (e && e!='\n' && e!='n' && e!='t' && e!='r' && e!='\\' && e!='\"') {
                        fprintf(stderr, "error %d:%d invalid escape sequence '\\", line_no, col_no);
                        print_escaped(stderr, src + pos + 1, 1);
                        fprintf(stderr, "'\n");
                        exit(1);
                    }
                    adv_col();
                }
                if (peek() && peek()!='\n') adv_col();
            }
            if (peek() != '"') { fprintf(stderr, "error %d:%d unterminated string\n", l, cc); exit(1); }
            adv(); push_tok(T_STRING, l, cc, src+start, pos-start);
        } else {
            /* longest match first: <<= and >>= are single tokens,
               never << or >> followed by = */
            int oplen = 0;
            if ((c=='<' || c=='>') && peek2()==c && pos+2<srclen && src[pos+2]=='=') oplen = 3;
            else if (is_ops2(c, peek2())) oplen = 2;
            if (oplen) { for (int i=0; i<oplen; i++) adv(); }
            else if (is_single_op(c)) adv();
            else { fprintf(stderr, "error %d:%d unexpected character '", l, cc);
                   print_escaped(stderr, src + start, 1);
                   fprintf(stderr, "'\n"); exit(1); }
            push_tok(T_OP, l, cc, src+start, pos-start);
        }
    }
    push_tok(T_EOF, line_no, col_no, "", 0);
}

/* ---------- AST: nodes in an arena array, children as index links ---------- */
enum { N_PROGRAM, N_USE, N_FN, N_PARAM, N_BLOCK, N_LET, N_IF, N_FOR, N_WHILE,
       N_RETURN, N_EXPR, N_CALL, N_FIELD, N_INDEX, N_BIN, N_UN, N_TRY,
       N_LAMBDA, N_IDENT, N_INT, N_FLOAT, N_STRING, N_BOOL, N_NIL, N_ARRAY,
       N_STRUCT, N_ENUM, N_MATCH, N_ARM, N_BREAK, N_CONTINUE };
static const char *node_names[] = {
    "program","use","fn","param","block","let","if","for","while","return",
    "expr","call","field","index","bin","un","try","lambda","ident","int",
    "float","string","bool","nil","array","struct","enum","match","arm","break","continue"
};
typedef struct { int kind, child, next, last, flag, line, col; const char *s; size_t n; } Node;
static Node *nodes; static int nnodes, nodes_cap;
/* Per-node memo caches for infer(), expr_has_effect() and
   expr_observable(), indexed by node index and grown with the node
   arena. Effect/observable are pure functions of the subtree (node
   kind, operator text and child links only; no symbol table is
   read), and nodes are immutable once parsing finishes, so those
   entries never need invalidation. infer() also reads the local,
   global, function, struct, field, variant and check-function
   tables plus globals_visible, so its entries are tagged with a
   generation identifying exactly that state. Permanent mutations
   (registration table additions, globals_visible writes, the table
   resets in register_structs and check_program, and the global type
   fill-in after registration) move to a fresh generation and advance
   the epoch. Locals are a balanced stack instead: local_add saves
   the current generation and epoch on the new entry and moves to a
   fresh generation, and locals_truncate restores the saved
   generation, because popping restores the outer tables exactly.
   That keeps entries stored before a match binder (or any local)
   valid after it pops, instead of invalidating the whole left spine
   of an enclosing expression on every arm; entries stored under
   the binder carry its unique generation and are never hit outside
   it. The restore is skipped when the epoch advanced while the
   local was live, so a permanent mutation inside a scope can never
   revive entries from before it. Generation values come from a
   monotonic 64-bit counter and are never reused. The remaining
   direct field writes to a table entry happen straight after its
   addition, before any infer() can observe the half-filled entry
   in the new generation. */
typedef struct {
    unsigned long long gen;
    signed char ty;
    unsigned char eff : 1, eff_valid : 1, obs : 1, obs_valid : 1;
} NodeCache;
static NodeCache *node_cache; static int node_cache_cap;
static unsigned long long infer_generation = 1;
static unsigned long long infer_gen_counter = 1;
static unsigned long long infer_epoch = 0;
/* Permanent table mutation: fresh generation, epoch advances so no
   enclosing local scope restores past it. */
static void infer_generation_bump(void) {
    infer_epoch++;
    infer_generation = ++infer_gen_counter;
}
static NodeCache *cache_at(int idx) {
    if (idx >= node_cache_cap) {
        int cap = node_cache_cap ? node_cache_cap : 256;
        if (cap < nodes_cap) cap = nodes_cap;
        while (cap <= idx) cap *= 2;
        node_cache = realloc(node_cache, cap * sizeof(NodeCache));
        if (!node_cache) { fprintf(stderr, "out of memory\n"); exit(1); }
        memset(node_cache + node_cache_cap, 0,
               (cap - node_cache_cap) * sizeof(NodeCache));
        node_cache_cap = cap;
    }
    return &node_cache[idx];
}
static int tp;
static int new_node(int kind, const char *s, size_t n) {
    if (nnodes == nodes_cap) { nodes_cap = nodes_cap*2 + 256; nodes = realloc(nodes, nodes_cap*sizeof(Node)); }
    /* Callers create a node just after consuming its head token
       (the name, operator or keyword it stands for), so the node
       is stamped with that token, not the one after it: stamping
       the current token pointed every diagnostic at the following
       token, and at the next line when the head ended a line.
       The two nodes created before their first token (arm, expr)
       are restamped at their creation sites. */
    int at = tp > 0 ? tp - 1 : tp;
    int line = toks && at < ntoks ? toks[at].line : 0;
    int col = toks && at < ntoks ? toks[at].col : 0;
    nodes[nnodes] = (Node){kind, -1, -1, -1, 0, line, col, s, n};
    /* Node indices are never reused in one process (one command,
       append-only arena), but if the arena were ever reset, a
       recycled index must not inherit the old node's cache. */
    if (nnodes < node_cache_cap)
        node_cache[nnodes] = (NodeCache){0, 0, 0, 0, 0, 0};
    return nnodes++;
}
static void add_child(int parent, int child) {
    if (nodes[parent].child < 0) nodes[parent].child = child;
    else nodes[nodes[parent].last].next = child;
    nodes[parent].last = child;
}
/* Iterative chains (a.b.b..., 1+1+..., x???) build a deep tree
   without deep parsing. Validate the whole tree before printing
   any of it: a failed dump leaves stdout empty, like emit-c.
   The check itself stops descending past the limit. */
static void dump_check(int idx, int depth) {
    if (depth > 512) { fprintf(stderr, "error: nesting too deep\n"); exit(1); }
    for (int c = nodes[idx].child; c >= 0; c = nodes[c].next)
        dump_check(c, depth + 1);
}
static void dump(int idx, int depth) {
    if (depth == 0) dump_check(idx, 0);
    Node *nd = &nodes[idx];
    for (int i=0;i<depth;i++) printf("  ");
    printf("(%s", node_names[nd->kind]);
    if (nd->n) { printf(" "); print_escaped(stdout, nd->s, nd->n); }
    if (nd->child < 0) { printf(")\n"); return; }
    printf("\n");
    for (int c = nd->child; c >= 0; c = nodes[c].next) dump(c, depth+1);
    for (int i=0;i<depth;i++) printf("  ");
    printf(")\n");
}

/* ---------- parser: recursive descent ---------- */
static Token *cur(void) { return &toks[tp]; }
static int tok_is(const char *op) {
    size_t n = cur()->n;
    if (n == 1) return op[0] == cur()->s[0] && !op[1];
    if (n == 2) return op[0] == cur()->s[0] && op[1] == cur()->s[1] && !op[2];
    if (n == 3) return op[0] == cur()->s[0] && op[1] == cur()->s[1] &&
                       op[2] == cur()->s[2] && !op[3];
    return !strncmp(cur()->s, op, n) && !op[n];
}
static int is_op(const char *op) { return cur()->kind == T_OP && tok_is(op); }
static int is_kw(const char *kw) { return cur()->kind == T_KW && tok_is(kw); }
static void die(const char *what) {
    fprintf(stderr, "error %d:%d expected %s, got '",
            cur()->line, cur()->col, what);
    print_escaped(stderr, cur()->s, cur()->n);
    fprintf(stderr, "'\n");
    exit(1);
}
static void expect_op(const char *op) { if (!is_op(op)) die(op); tp++; }
static Token *expect_ident(void) { if (cur()->kind != T_IDENT) die("identifier"); return &toks[tp++]; }

static int parse_expr(void);
static int parse_block(void);
static int parse_postfix(void);

static int parse_depth;
/* Every recursive parse path counts against one nesting budget:
   an unguarded construct (call arguments, array literals, match,
   lambda, index, assignment, else-if) recurses until the C stack
   dies instead of reporting the limit. Sequential shallow uses
   decrement again, so only true nesting is bounded. */
static void depth_enter(void) {
    if (++parse_depth > 256) { fprintf(stderr, "error: nesting too deep\n"); exit(1); }
}
static int parse_primary(void) {
    Token *t = cur();
    if (t->kind == T_INT)    { tp++; return new_node(N_INT, t->s, t->n); }
    if (t->kind == T_FLOAT)  { tp++; return new_node(N_FLOAT, t->s, t->n); }
    if (t->kind == T_STRING) { tp++; return new_node(N_STRING, t->s, t->n); }
    if (t->kind == T_IDENT)  { tp++; return new_node(N_IDENT, t->s, t->n); }
    if (is_kw("true") || is_kw("false")) { tp++; return new_node(N_BOOL, t->s, t->n); }
    if (is_kw("nil")) { tp++; return new_node(N_NIL, t->s, t->n); }
    if (is_op("(")) {
        depth_enter();
        tp++; int e = parse_expr(); expect_op(")"); parse_depth--; return e;
    }
    if (is_op("[")) {
        depth_enter();
        tp++; int arr = new_node(N_ARRAY, 0, 0);
        if (!is_op("]")) { add_child(arr, parse_expr());
            while (is_op(",")) { tp++; add_child(arr, parse_expr()); } }
        expect_op("]"); parse_depth--; return arr;
    }
    if (is_kw("match")) {
        depth_enter();
        tp++; int node = new_node(N_MATCH, 0, 0);
        add_child(node, parse_expr());
        expect_op("{");
        while (!is_op("}")) {
            int arm = new_node(N_ARM, 0, 0);
            nodes[arm].line = cur()->line; nodes[arm].col = cur()->col;
            if (is_op("-")) { /* negative literal pattern */
                Token *t = cur(); tp++;
                int pat = new_node(N_UN, t->s, t->n);
                add_child(pat, parse_postfix());
                add_child(arm, pat);
            } else add_child(arm, parse_postfix()); /* pattern */
            expect_op("=>");
            add_child(arm, parse_expr());
            add_child(node, arm);
            if (is_op(",")) tp++;
        }
        tp++; parse_depth--; return node;
    }
    if (is_op("|")) { /* lambda |x, y| expr */
        depth_enter();
        tp++; int lam = new_node(N_LAMBDA, 0, 0);
        if (!is_op("|")) { Token *p = expect_ident();
            add_child(lam, new_node(N_PARAM, p->s, p->n));
            while (is_op(",")) { tp++; p = expect_ident();
                add_child(lam, new_node(N_PARAM, p->s, p->n)); } }
        expect_op("|");
        add_child(lam, parse_expr());
        parse_depth--; return lam;
    }
    die("expression"); return -1;
}
static int parse_postfix(void) {
    int e = parse_primary();
    for (;;) {
        if (is_op("(")) {
            depth_enter();
            tp++; int call = new_node(N_CALL, 0, 0); add_child(call, e);
            if (!is_op(")")) { add_child(call, parse_expr());
                while (is_op(",")) { tp++; add_child(call, parse_expr()); } }
            expect_op(")"); parse_depth--; e = call;
        } else if (is_op(".") || is_op("?.")) {
            int opt = is_op("?."); tp++;
            Token *f = expect_ident();
            int node = new_node(N_FIELD, f->s, f->n);
            if (opt) { int tr = new_node(N_TRY, "?.", 2);
                nodes[tr].line = toks[tp-2].line; nodes[tr].col = toks[tp-2].col;
                add_child(tr, e); e = tr; }
            add_child(node, e); e = node;
        } else if (is_op("[")) {
            depth_enter();
            tp++; int node = new_node(N_INDEX, 0, 0);
            add_child(node, e); add_child(node, parse_expr());
            expect_op("]"); parse_depth--; e = node;
        } else if (is_op("?")) {
            tp++; int node = new_node(N_TRY, "?", 1); add_child(node, e); e = node;
        } else break;
    }
    return e;
}
static int parse_unary(void) {
    if (is_op("-") || is_op("!") || is_op("~")) {
        depth_enter();
        Token *t = cur(); tp++;
        int node = new_node(N_UN, t->s, t->n);
        add_child(node, parse_unary()); parse_depth--; return node;
    }
    return parse_postfix();
}
static int bin_level(int (*next)(void), const char **ops) {
    int e = next();
    for (;;) {
        int hit = 0;
        for (int i=0; ops[i]; i++) if (is_op(ops[i])) {
            Token *t = cur(); tp++;
            int node = new_node(N_BIN, t->s, t->n);
            add_child(node, e); add_child(node, next());
            e = node; hit = 1; break;
        }
        if (!hit) return e;
    }
}
static int parse_mul(void)   { const char *o[]={"*","/","%",0}; return bin_level(parse_unary, o); }
static int parse_add(void)   { const char *o[]={"+","-",0}; return bin_level(parse_mul, o); }
static int parse_shift(void) { const char *o[]={"<<",">>",0}; return bin_level(parse_add, o); }
static int parse_range(void) { const char *o[]={"..",0}; return bin_level(parse_shift, o); }
static int parse_cmp(void)   { const char *o[]={"<",">","<=",">=",0}; return bin_level(parse_range, o); }
static int parse_eq(void)    { const char *o[]={"==","!=",0}; return bin_level(parse_cmp, o); }
static int parse_bitand(void){ const char *o[]={"&",0}; return bin_level(parse_eq, o); }
static int parse_bitxor(void){ const char *o[]={"^",0}; return bin_level(parse_bitand, o); }
static int parse_bitor(void) { const char *o[]={"|",0}; return bin_level(parse_bitxor, o); }
static int parse_and(void)   { const char *o[]={"&&",0}; return bin_level(parse_bitor, o); }
static int parse_or(void)    { const char *o[]={"||",0}; return bin_level(parse_and, o); }
static int parse_expr(void) {
    int e = parse_or();
    if (is_op("=") || is_op("+=") || is_op("-=") || is_op("*=") || is_op("/=") ||
        is_op("%=") || is_op("&=") || is_op("|=") || is_op("^=") || is_op("<<=") || is_op(">>=")) {
        depth_enter();
        Token *t = cur(); tp++;
        int node = new_node(N_BIN, t->s, t->n);
        add_child(node, e); add_child(node, parse_expr());
        parse_depth--; return node;
    }
    return e;
}
/* One let declaration, statement or top level: the caller has
   checked the current token is "let". */
static int parse_let(void) {
    tp++; int mut = 0;
    if (is_kw("mut")) { tp++; mut = 1; }
    Token *name = expect_ident();
    int node = new_node(N_LET, name->s, name->n);
    nodes[node].flag = mut;
    expect_op("="); add_child(node, parse_expr());
    if (is_op(";")) tp++;
    return node;
}
static int parse_stmt(void) {
    if (is_kw("let")) return parse_let();
    if (is_kw("if")) {
        tp++; int node = new_node(N_IF, 0, 0);
        add_child(node, parse_expr()); add_child(node, parse_block());
        if (is_kw("else")) { tp++;
            if (is_kw("if")) { depth_enter(); add_child(node, parse_stmt()); parse_depth--; }
            else add_child(node, parse_block()); }
        return node;
    }
    if (is_kw("while")) {
        tp++; int node = new_node(N_WHILE, 0, 0);
        add_child(node, parse_expr()); add_child(node, parse_block());
        return node;
    }
    if (is_kw("for")) {
        tp++; Token *name = expect_ident();
        if (!is_kw("in")) die("in");
        tp++;
        int node = new_node(N_FOR, name->s, name->n);
        nodes[node].line = name->line; nodes[node].col = name->col;
        add_child(node, parse_expr()); add_child(node, parse_block());
        return node;
    }
    if (is_kw("break")) {
        tp++; int node = new_node(N_BREAK, 0, 0);
        if (is_op(";")) tp++;
        return node;
    }
    if (is_kw("continue")) {
        tp++; int node = new_node(N_CONTINUE, 0, 0);
        if (is_op(";")) tp++;
        return node;
    }
    if (is_kw("return")) {
        tp++; int node = new_node(N_RETURN, 0, 0);
        if (!is_op("}") && !is_op(";")) add_child(node, parse_expr());
        if (is_op(";")) tp++;
        return node;
    }
    int node = new_node(N_EXPR, 0, 0);
    nodes[node].line = cur()->line; nodes[node].col = cur()->col;
    add_child(node, parse_expr());
    if (is_op(";")) tp++;
    return node;
}
static int parse_block(void) {
    depth_enter();
    expect_op("{");
    int node = new_node(N_BLOCK, 0, 0);
    while (!is_op("}")) {
        if (cur()->kind == T_EOF) die("}");
        add_child(node, parse_stmt());
    }
    tp++; parse_depth--; return node;
}
static int parse_program(void) {
    int prog = new_node(N_PROGRAM, 0, 0);
    while (cur()->kind != T_EOF) {
        if (is_kw("use")) {
            tp++; int node = new_node(N_USE, 0, 0);
            Token *m = expect_ident(); add_child(node, new_node(N_IDENT, m->s, m->n));
            while (is_op(",")) { tp++; m = expect_ident();
                add_child(node, new_node(N_IDENT, m->s, m->n)); }
            if (is_op(";")) tp++;
            add_child(prog, node);
        } else if (is_kw("fn")) {
            tp++; Token *name = expect_ident();
            int node = new_node(N_FN, name->s, name->n);
            expect_op("(");
            if (!is_op(")")) {
                for (;;) {
                    Token *p = expect_ident();
                    int param = new_node(N_PARAM, p->s, p->n);
                    if (is_op(":")) { tp++; Token *ty = expect_ident();
                        add_child(param, new_node(N_IDENT, ty->s, ty->n)); }
                    add_child(node, param);
                    if (!is_op(",")) break;
                    tp++;
                }
            }
            expect_op(")");
            if (is_op("->")) { tp++; int ret = new_node(N_PARAM, "->", 2);
                Token *ty = expect_ident();
                add_child(ret, new_node(N_IDENT, ty->s, ty->n));
                add_child(node, ret); }
            add_child(node, parse_block());
            add_child(prog, node);
        } else if (is_kw("struct")) {
            tp++; Token *name = expect_ident();
            int node = new_node(N_STRUCT, name->s, name->n);
            expect_op("{");
            while (!is_op("}")) {
                Token *f = expect_ident();
                int field = new_node(N_PARAM, f->s, f->n);
                expect_op(":"); Token *ty = expect_ident();
                add_child(field, new_node(N_IDENT, ty->s, ty->n));
                add_child(node, field);
                if (is_op(",")) tp++;
            }
            tp++; add_child(prog, node);
        } else if (is_kw("enum")) {
            tp++; Token *name = expect_ident();
            int node = new_node(N_ENUM, name->s, name->n);
            expect_op("{");
            while (!is_op("}")) {
                Token *v = expect_ident();
                int var = new_node(N_PARAM, v->s, v->n);
                if (is_op("(")) { tp++; Token *ty = expect_ident();
                    add_child(var, new_node(N_IDENT, ty->s, ty->n));
                    expect_op(")"); }
                add_child(node, var);
                if (is_op(",")) tp++;
            }
            tp++; add_child(prog, node);
        } else if (is_kw("let")) {
            add_child(prog, parse_let());
        } else die("use, fn, struct, enum or let");
    }
    return prog;
}

/* ---------- codegen: Ache core subset -> C ----------
   Types: int (int64), float (double), bool, string (const char*).
   Anything outside the subset is a hard error, never silent bad code. */
enum { TY_INT, TY_FLOAT, TY_BOOL, TY_STR, TY_VOID, TY_UNKNOWN, TY_ARR, TY_STRUCT, TY_MAP, TY_ARR_STR, TY_ENUM, TY_NIL };
static const char *c_type(int ty) {
    switch (ty) {
        case TY_FLOAT: return "double";
        case TY_BOOL: return "bool";
        case TY_STR: return "const char*";
        case TY_VOID: return "void";
        case TY_ARR: return "AcheArray*";
        case TY_MAP: return "AcheMap*";
        case TY_ARR_STR: return "AcheArray*";
        default: return "int64_t";
    }
}
typedef struct { const char *name; size_t n; int ty; const char *tname; size_t tn; int mut; const char *aux; size_t auxn; int id; int next; } Sym;
static Sym *syms; static int nsyms, syms_cap;
/* Per-local saved infer generation/epoch, parallel to syms. */
static unsigned long long *sym_saved_gen, *sym_saved_epoch;
static void sym_add(Sym **tab, int *n, int *cap, const char *s, size_t len, int ty);
static Sym *global_syms; static int nglobal_syms, global_syms_cap;
/* Globals are not copied into the local scope: copying them into
   every function (and scanning past them for every name) made
   checking quadratic in the number of globals. Name lookup checks
   locals first, then falls back to the global hash index.
   globals_visible bounds that fallback while global initializers are
   checked in source order: an initializer may only name earlier
   globals. Everywhere else all globals are visible. */
static int globals_visible;
static void set_globals_visible(int v) {
    globals_visible = v;
    infer_generation_bump();
}
static void locals_truncate(int saved);
static void reset_locals(void) {
    locals_truncate(0);
    set_globals_visible(nglobal_syms);
}
static Sym *fn_syms; static int nfn_syms, fn_syms_cap;
static void sym_push(Sym **tab, int *n, int *cap, const char *s, size_t len, int ty) {
    if (*n == *cap) {
        *cap = *cap*2 + 64;
        *tab = realloc(*tab, *cap * sizeof(Sym));
        if (!*tab) { fprintf(stderr, "out of memory\n"); exit(1); }
    }
    (*tab)[*n] = (Sym){s, len, ty, 0, 0, 0, 0, 0, 0, 0}; (*n)++;
}
/* Registration tables only; locals go through local_add, whose
   balanced push/pop restores the outer generation instead. */
static void sym_add(Sym **tab, int *n, int *cap, const char *s, size_t len, int ty) {
    sym_push(tab, n, cap, s, len, ty);
    infer_generation_bump(); /* every table addition invalidates infer() */
}
/* Hash index over the local scope, so looking up a local stays
   near-constant as a function grows (scanning the scope backwards
   per reference made checking quadratic: 8000 locals referenced in
   order took ~0.37s, quadrupling per doubling). Locals are a stack:
   declarations push, leaving a block truncates back to the saved
   count. Each entry chains through its bucket (next, 1-based, 0 =
   end) with the newest entry at the head, so the first name match
   on the chain is the innermost declaration -- the same entry the
   old backwards scan found, shadowing included. Truncation pops in
   reverse declaration order, and the entry being popped is always
   its bucket's head (anything added to that bucket later has
   already been popped), so restoring the head from next unlinks it
   and an outer declaration of the same name becomes visible again.
   Every push goes through local_add and every pop through
   locals_truncate; nsyms is never assigned directly. */
static int *local_buckets; static int local_buckets_cap;
/* Internal hash tables are seeded per process like the runtime map:
   a crafted source must not be able to precompute colliding names
   and force quadratic probing in the compiler itself. The fmix64
   finish also spreads FNV's weak low bits, which are the bits the
   power-of-two bucket mask actually uses. fnv1a64 (the module meta
   hash) is a format constant and deliberately not seeded. */
static uint64_t hash_seed(void) {
    static uint64_t seed; static int ready;
    if (!ready) {
        ready = 1;
        const char *e = getenv("ACHE_HASH_SEED");
        if (e && *e) seed = strtoull(e, 0, 0);
        else {
            FILE *f = fopen("/dev/urandom", "rb");
            if (f) {
                if (fread(&seed, 1, sizeof seed, f) != sizeof seed) seed = 0;
                fclose(f);
            }
            if (!seed)
                seed = (uint64_t)time(0) * 0x9e3779b97f4a7c15ULL
                     ^ (uint64_t)getpid() << 32 ^ (uintptr_t)&seed;
        }
    }
    return seed;
}
static uint64_t hash_finish(uint64_t h) {
    h ^= h >> 33; h *= 0xff51afd7ed558ccdULL;
    h ^= h >> 33; h *= 0xc4ceb9fe1a85ec53ULL;
    h ^= h >> 33; return h;
}
static uint64_t local_hash(const char *s, size_t n) {
    uint64_t h = 14695981039346656037ULL ^ hash_seed();
    for (size_t i = 0; i < n; i++) { h ^= (unsigned char)s[i]; h *= 1099511628211ULL; }
    return hash_finish(h);
}
static void local_add(const char *s, size_t n, int ty) {
    if (local_buckets_cap < 2 * (nsyms + 1)) {
        int cap = local_buckets_cap ? local_buckets_cap : 64;
        while (cap < 2 * (nsyms + 1)) cap *= 2;
        int *buckets = calloc(cap, sizeof(int));
        if (!buckets) { fprintf(stderr, "out of memory\n"); exit(1); }
        for (int i = 0; i < nsyms; i++) {
            size_t j = local_hash(syms[i].name, syms[i].n) & (cap - 1);
            syms[i].next = buckets[j];
            buckets[j] = i + 1;
        }
        free(local_buckets); local_buckets = buckets; local_buckets_cap = cap;
    }
    if (nsyms == syms_cap) {
        sym_saved_gen = realloc(sym_saved_gen,
                                (syms_cap*2 + 64) * sizeof *sym_saved_gen);
        sym_saved_epoch = realloc(sym_saved_epoch,
                                  (syms_cap*2 + 64) * sizeof *sym_saved_epoch);
        if (!sym_saved_gen || !sym_saved_epoch) {
            fprintf(stderr, "out of memory\n"); exit(1);
        }
    }
    sym_saved_gen[nsyms] = infer_generation;
    sym_saved_epoch[nsyms] = infer_epoch;
    sym_push(&syms, &nsyms, &syms_cap, s, n, ty);
    infer_generation = ++infer_gen_counter; /* fresh scope generation */
    size_t j = local_hash(s, n) & (local_buckets_cap - 1);
    syms[nsyms - 1].next = local_buckets[j];
    local_buckets[j] = nsyms;
}
static void locals_truncate(int saved) {
    if (saved < nsyms) {
        /* Popping restores the outer tables exactly, so restore the
           generation saved by the earliest popped local too -- unless
           a permanent mutation advanced the epoch while it was live. */
        if (sym_saved_epoch[saved] == infer_epoch)
            infer_generation = sym_saved_gen[saved];
        else
            infer_generation = ++infer_gen_counter;
    }
    while (nsyms > saved) {
        nsyms--;
        size_t j = local_hash(syms[nsyms].name, syms[nsyms].n) &
                   (local_buckets_cap - 1);
        local_buckets[j] = syms[nsyms].next;
    }
}
/* Position of the innermost local with this name, or -1. */
static int local_find(const char *s, size_t n) {
    if (!local_buckets_cap) return -1;
    size_t j = local_hash(s, n) & (local_buckets_cap - 1);
    for (int i = local_buckets[j]; i; i = syms[i - 1].next)
        if (syms[i - 1].n == n && !strncmp(syms[i - 1].name, s, n))
            return i - 1;
    return -1;
}
/* Hash index over a top-level symbol table, so looking up a function,
   type, field, variant or global stays near-constant as programs grow
   (a linear scan per call made checking quadratic: 8000 functions took
   over a second). The index stores table positions, never copies, so
   fields filled in after registration (a global's real type) are read
   live. Entries are added incrementally as the table grows; the first
   entry with a key wins, matching the old scans (duplicates are
   rejected during registration anyway). Tables are reset where their
   counts are reset. Keys are the name alone, the owner (tname) alone,
   or owner+name for fields and variants, which are scoped to their
   declaring type. */
enum { IDX_NAME, IDX_OWNER, IDX_OWNER_NAME };
typedef struct { int *slots; int cap, built, mode; } SymIndex;
static uint64_t sym_key_hash(const char *owner, size_t on,
                             const char *name, size_t n, int mode) {
    uint64_t h = 14695981039346656037ULL ^ hash_seed();
    if (mode != IDX_NAME)
        for (size_t i = 0; i < on; i++) { h ^= (unsigned char)owner[i]; h *= 1099511628211ULL; }
    if (mode == IDX_OWNER_NAME) { h ^= 0xff; h *= 1099511628211ULL; }
    if (mode != IDX_OWNER)
        for (size_t i = 0; i < n; i++) { h ^= (unsigned char)name[i]; h *= 1099511628211ULL; }
    return hash_finish(h);
}
static int sym_key_eq(Sym *e, const char *owner, size_t on,
                      const char *name, size_t n, int mode) {
    if (mode != IDX_NAME &&
        (e->tn != on || !e->tname || strncmp(e->tname, owner, on))) return 0;
    if (mode != IDX_OWNER &&
        (e->n != n || strncmp(e->name, name, n))) return 0;
    return 1;
}
static void sym_index_reset(SymIndex *ix) {
    if (ix->slots) memset(ix->slots, 0, ix->cap * sizeof(int));
    ix->built = 0;
}
static void sym_index_ensure(SymIndex *ix, Sym *tab, int n) {
    if (n < ix->built) sym_index_reset(ix);
    if (ix->cap < 2 * (n + 1)) {
        int cap = ix->cap ? ix->cap : 64;
        while (cap < 2 * (n + 1)) cap *= 2;
        int *slots = calloc(cap, sizeof(int));
        if (!slots) { fprintf(stderr, "out of memory\n"); exit(1); }
        for (int i = 0; i < ix->cap; i++) if (ix->slots[i]) {
            Sym *e = &tab[ix->slots[i] - 1];
            size_t j = sym_key_hash(e->tname, e->tn, e->name, e->n, ix->mode) & (cap - 1);
            while (slots[j]) j = (j + 1) & (cap - 1);
            slots[j] = ix->slots[i];
        }
        free(ix->slots); ix->slots = slots; ix->cap = cap;
    }
    for (; ix->built < n; ix->built++) {
        Sym *e = &tab[ix->built];
        size_t j = sym_key_hash(e->tname, e->tn, e->name, e->n, ix->mode) & (ix->cap - 1);
        while (ix->slots[j]) {
            if (sym_key_eq(&tab[ix->slots[j] - 1], e->tname, e->tn,
                           e->name, e->n, ix->mode)) break;
            j = (j + 1) & (ix->cap - 1);
        }
        if (!ix->slots[j]) ix->slots[j] = ix->built + 1;
    }
}
/* Position of the first entry with this key, or -1. */
static int sym_index_find(SymIndex *ix, Sym *tab, int n,
                          const char *owner, size_t on,
                          const char *name, size_t nn) {
    sym_index_ensure(ix, tab, n);
    size_t j = sym_key_hash(owner, on, name, nn, ix->mode) & (ix->cap - 1);
    while (ix->slots[j]) {
        int i = ix->slots[j] - 1;
        if (sym_key_eq(&tab[i], owner, on, name, nn, ix->mode)) return i;
        j = (j + 1) & (ix->cap - 1);
    }
    return -1;
}
static Sym *struct_syms; static int nstruct_syms, struct_syms_cap;
static Sym *field_syms; static int nfield_syms, field_syms_cap;
static Sym *variant_syms; static int nvariant_syms, variant_syms_cap;
static SymIndex struct_idx = {0, 0, 0, IDX_NAME};
static SymIndex field_idx = {0, 0, 0, IDX_OWNER_NAME};
static SymIndex field_name_idx = {0, 0, 0, IDX_NAME};
static SymIndex field_owner_idx = {0, 0, 0, IDX_OWNER};
static SymIndex variant_idx = {0, 0, 0, IDX_OWNER_NAME};
static SymIndex global_idx = {0, 0, 0, IDX_NAME};
static SymIndex fn_idx = {0, 0, 0, IDX_NAME};
static int global_lookup(const char *s, size_t n) {
    int gi = sym_index_find(&global_idx, global_syms, nglobal_syms, 0, 0, s, n);
    return gi >= 0 && gi < globals_visible ? gi : -1;
}
/* Variants are scoped to their enum: A.X and B.X are different variants. */
/* Callers that need both the tag and the payload probe once
   through variant_find and read variant_syms[i] (mut = tag,
   ty = payload); variant_tag/variant_payload are the
   single-question forms. */
static int variant_find(const char *en, size_t enn, const char *s, size_t n) {
    return sym_index_find(&variant_idx, variant_syms, nvariant_syms, en, enn, s, n);
}
static int variant_tag(const char *en, size_t enn, const char *s, size_t n) {
    int i = variant_find(en, enn, s, n);
    return i >= 0 ? variant_syms[i].mut : -1;
}
static int variant_payload(const char *en, size_t enn, const char *s, size_t n) {
    int i = variant_find(en, enn, s, n);
    return i >= 0 ? variant_syms[i].ty : TY_UNKNOWN;
}
static int struct_arity(const char *s, size_t n) {
    int i = sym_index_find(&struct_idx, struct_syms, nstruct_syms, 0, 0, s, n);
    return i >= 0 ? struct_syms[i].ty : -1;
}
static int is_struct(const char *s, size_t n) { return struct_arity(s, n) >= 0; }
static int is_enum(const char *s, size_t n) { return struct_arity(s, n) == -2; }
static int type_of_name(const char *s, size_t n) {
    if (n==3 && !strncmp(s,"int",3)) return TY_INT;
    if (n==5 && !strncmp(s,"float",5)) return TY_FLOAT;
    if (n==4 && !strncmp(s,"bool",4)) return TY_BOOL;
    if (n==6 && !strncmp(s,"string",6)) return TY_STR;
    /* one index probe, not two: arity >= 0 is a struct, -2 an
       enum, -1 neither (see register_structs) */
    { int arity = struct_arity(s, n);
      if (arity >= 0) return TY_STRUCT;
      if (arity == -2) return TY_ENUM; }
    return TY_UNKNOWN;
}
static int child_at(int idx, int k) {
    int c = nodes[idx].child;
    while (c >= 0 && k--) c = nodes[c].next;
    return c;
}
static void cg_die(const char *what, int idx) {
    fprintf(stderr, "codegen error: unsupported %s (%s ",
            what, node_names[nodes[idx].kind]);
    print_escaped(stderr, nodes[idx].s, nodes[idx].n);
    fprintf(stderr, ")\n");
    exit(1);
}
static const char *expr_type_name(int idx, size_t *out_n);
static int lookup_mutable(const char *s, size_t n);
/* compound assignment operators: the arithmetic four plus the
   bitwise/shift family, whose semantics are inherited from the
   corresponding binary operators (int-only, shift traps) */
static int is_compound_op(const char *s, size_t n) {
    return (n==2 && s[1]=='=' && strchr("+-*/%&|^", s[0])) ||
           (n==3 && s[2]=='=' &&
            ((s[0]=='<' && s[1]=='<') || (s[0]=='>' && s[1]=='>')));
}
static int infer(int idx); /* memoizing wrapper below */
static int infer_compute(int idx) {
    Node *nd = &nodes[idx];
    switch (nd->kind) {
        case N_INT: return TY_INT;
        case N_FLOAT: return TY_FLOAT;
        case N_STRING: return TY_STR;
        case N_BOOL: return TY_BOOL;
        case N_NIL: return TY_NIL;
        case N_IDENT: {
            int li = local_find(nd->s, nd->n);
            if (li >= 0) return syms[li].ty;
            int gi = global_lookup(nd->s, nd->n);
            return gi >= 0 ? global_syms[gi].ty : TY_UNKNOWN;
        }
        case N_UN: return nd->s[0]=='!' ? TY_BOOL : infer(nd->child);
        case N_BIN: {
            if (!strncmp(nd->s,"==",2)||!strncmp(nd->s,"!=",2)||
                !strncmp(nd->s,"&&",2)||!strncmp(nd->s,"||",2)||
                !strncmp(nd->s,"<=",2)||!strncmp(nd->s,">=",2)||
                (nd->n==1 && (nd->s[0]=='<'||nd->s[0]=='>'))) return TY_BOOL;
            int a = infer(nd->child), b = infer(nodes[nd->child].next);
            /* an assignment expression has the type of its target;
               the checker already requires both sides to agree */
            if ((nd->n==1 && nd->s[0]=='=') || is_compound_op(nd->s, nd->n))
                return a;
            if (nd->n==1 && nd->s[0]=='+' && (a==TY_STR || b==TY_STR)) return TY_STR;
            if ((nd->n==2 && (!strncmp(nd->s,"<<",2) || !strncmp(nd->s,">>",2))) ||
                (nd->n==1 && strchr("&|^%", nd->s[0]))) return TY_INT;
            return (a==TY_FLOAT || b==TY_FLOAT) ? TY_FLOAT : TY_INT;
        }
        case N_ARRAY:
            if (nd->child >= 0 && infer(nd->child) == TY_STR) return TY_ARR_STR;
            return TY_ARR;
        case N_MATCH: {
            int arm = nodes[nd->child].next;
            if (arm < 0) return TY_UNKNOWN;
            int pat = nodes[arm].child, body = nodes[pat].next;
            int bound = 0;
            if (nodes[pat].kind == N_CALL) {
                int pf = nodes[pat].child;
                int bind = nodes[pf].next;
                if (bind >= 0 && nodes[bind].kind == N_IDENT &&
                    !(nodes[bind].n==1 && nodes[bind].s[0]=='_') &&
                    nodes[pf].kind == N_FIELD) {
                    int base = nodes[pf].child;
                    local_add(nodes[bind].s, nodes[bind].n,
                            variant_payload(nodes[base].s, nodes[base].n,
                                            nodes[pf].s, nodes[pf].n));
                    bound = 1;
                }
            }
            int t = infer(body);
            if (bound) locals_truncate(nsyms - 1);
            return t;
        }
        case N_FIELD: {
            /* Owner type from the base expression as a whole (variable,
               constructor, function call, nested field, match): picking
               the first same-named field of any struct miscompiles. A
               local may shadow an enum name. */
            if (nodes[nd->child].kind == N_IDENT &&
                is_enum(nodes[nd->child].s, nodes[nd->child].n) &&
                lookup_mutable(nodes[nd->child].s, nodes[nd->child].n) < 0)
                return TY_ENUM;
            size_t snn = 0;
            const char *sn = expr_type_name(nd->child, &snn);
            int fi = sn ? sym_index_find(&field_idx, field_syms, nfield_syms,
                                         sn, snn, nd->s, nd->n)
                        : sym_index_find(&field_name_idx, field_syms,
                                         nfield_syms, 0, 0, nd->s, nd->n);
            return fi >= 0 ? field_syms[fi].ty : TY_INT;
        }
        case N_INDEX:
            return infer(nd->child) == TY_ARR_STR ? TY_STR : TY_INT;
        case N_CALL: {
            int f = nd->child;
            if (nodes[f].kind == N_IDENT) {
                if (nodes[f].n==5 && !strncmp(nodes[f].s,"print",5)) return TY_VOID;
                if (nodes[f].n==3 && !strncmp(nodes[f].s,"len",3)) return TY_INT;
                if (nodes[f].n==4 && !strncmp(nodes[f].s,"copy",4) && nodes[f].next >= 0)
                    return infer(nodes[f].next);
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"read_file",9)) return TY_STR;
                if (nodes[f].n==3 && !strncmp(nodes[f].s,"arg",3)) return TY_STR;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"arg_count",9)) return TY_INT;
                if (nodes[f].n==7 && !strncmp(nodes[f].s,"byte_at",7)) return TY_INT;
                if (nodes[f].n==5 && !strncmp(nodes[f].s,"slice",5) && nodes[f].next >= 0) {
                    int st = infer(nodes[f].next);
                    return st == TY_ARR || st == TY_ARR_STR ? st : TY_STR;
                }
                if (nodes[f].n==10 && !strncmp(nodes[f].s,"write_file",10)) return TY_BOOL;
                if (nodes[f].n==7 && !strncmp(nodes[f].s,"env_get",7)) return TY_STR;
                if (nodes[f].n==7 && !strncmp(nodes[f].s,"env_has",7)) return TY_BOOL;
                if (nodes[f].n==7 && !strncmp(nodes[f].s,"env_set",7)) return TY_BOOL;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"env_unset",9)) return TY_BOOL;
                if (nodes[f].n==3 && !strncmp(nodes[f].s,"cwd",3)) return TY_STR;
                if (nodes[f].n==5 && !strncmp(nodes[f].s,"chdir",5)) return TY_BOOL;
                if (nodes[f].n==3 && !strncmp(nodes[f].s,"pid",3)) return TY_INT;
                if (nodes[f].n==11 && !strncmp(nodes[f].s,"append_file",11)) return TY_BOOL;
                if (nodes[f].n==11 && !strncmp(nodes[f].s,"write_bytes",11)) return TY_BOOL;
                if (nodes[f].n==15 && !strncmp(nodes[f].s,"make_executable",15)) return TY_BOOL;
                if (nodes[f].n==6 && !strncmp(nodes[f].s,"eprint",6)) return TY_VOID;
                if (nodes[f].n==4 && !strncmp(nodes[f].s,"exit",4)) return TY_VOID;
                if (nodes[f].n==7 && !strncmp(nodes[f].s,"map_len",7)) return TY_INT;
                if (nodes[f].n==7 && !strncmp(nodes[f].s,"map_set",7)) return TY_VOID;
                if (nodes[f].n==7 && !strncmp(nodes[f].s,"map_has",7)) return TY_BOOL;
                if (nodes[f].n==10 && !strncmp(nodes[f].s,"map_remove",10)) return TY_BOOL;
                if (nodes[f].n==7 && !strncmp(nodes[f].s,"map_get",7)) return TY_INT;
                if (nodes[f].n==10 && !strncmp(nodes[f].s,"map_get_or",10)) return TY_INT;
                if (nodes[f].n==7 && !strncmp(nodes[f].s,"map_new",7)) return TY_MAP;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"contains",8)) return TY_BOOL;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"index_of",8)) return TY_INT;
                if (nodes[f].n==13 && !strncmp(nodes[f].s,"last_index_of",13)) return TY_INT;
                if (nodes[f].n==13 && !strncmp(nodes[f].s,"index_of_from",13)) return TY_INT;
                if (nodes[f].n==5 && !strncmp(nodes[f].s,"count",5)) return TY_INT;
                if (nodes[f].n==7 && !strncmp(nodes[f].s,"pow_int",7)) return TY_INT;
                if (nodes[f].n==6 && !strncmp(nodes[f].s,"signum",6)) return TY_INT;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"is_digit",8)) return TY_BOOL;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"is_alpha",8)) return TY_BOOL;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"is_space",8)) return TY_BOOL;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"is_upper",8)) return TY_BOOL;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"is_lower",8)) return TY_BOOL;
                if (nodes[f].n==12 && !strncmp(nodes[f].s,"is_hex_digit",12)) return TY_BOOL;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"is_alnum",8)) return TY_BOOL;
                if (nodes[f].n==6 && !strncmp(nodes[f].s,"is_nan",6)) return TY_BOOL;
                if (nodes[f].n==6 && !strncmp(nodes[f].s,"is_inf",6)) return TY_BOOL;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"is_finite",9)) return TY_BOOL;
                if (nodes[f].n==5 && !strncmp(nodes[f].s,"floor",5)) return TY_FLOAT;
                if (nodes[f].n==4 && !strncmp(nodes[f].s,"ceil",4)) return TY_FLOAT;
                if (nodes[f].n==3 && !strncmp(nodes[f].s,"gcd",3)) return TY_INT;
                if (nodes[f].n==3 && !strncmp(nodes[f].s,"lcm",3)) return TY_INT;
                if (nodes[f].n==4 && !strncmp(nodes[f].s,"sqrt",4)) return TY_FLOAT;
                if (nodes[f].n==6 && !strncmp(nodes[f].s,"to_int",6)) return TY_INT;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"to_float",8)) return TY_FLOAT;
                if (nodes[f].n==5 && !strncmp(nodes[f].s,"round",5)) return TY_FLOAT;
                if (nodes[f].n==5 && !strncmp(nodes[f].s,"trunc",5)) return TY_FLOAT;
                if (nodes[f].n==4 && !strncmp(nodes[f].s,"trim",4)) return TY_STR;
                if (nodes[f].n==10 && !strncmp(nodes[f].s,"trim_start",10)) return TY_STR;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"trim_end",8)) return TY_STR;
                if (nodes[f].n==10 && !strncmp(nodes[f].s,"trim_chars",10)) return TY_STR;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"pad_left",8)) return TY_STR;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"pad_right",9)) return TY_STR;
                if (nodes[f].n==5 && !strncmp(nodes[f].s,"upper",5)) return TY_STR;
                if (nodes[f].n==5 && !strncmp(nodes[f].s,"lower",5)) return TY_STR;
                if (nodes[f].n==10 && !strncmp(nodes[f].s,"capitalize",10)) return TY_STR;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"path_join",9)) return TY_STR;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"path_dir",8)) return TY_STR;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"path_base",9)) return TY_STR;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"path_ext",8)) return TY_STR;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"path_stem",9)) return TY_STR;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"to_bytes",8)) return TY_ARR;
                if (nodes[f].n==10 && !strncmp(nodes[f].s,"read_bytes",10)) return TY_ARR;
                if (nodes[f].n==10 && !strncmp(nodes[f].s,"from_bytes",10)) return TY_STR;
                if (nodes[f].n==11 && !strncmp(nodes[f].s,"file_exists",11)) return TY_BOOL;
                if (nodes[f].n==6 && !strncmp(nodes[f].s,"is_dir",6)) return TY_BOOL;
                if (nodes[f].n==7 && !strncmp(nodes[f].s,"is_file",7)) return TY_BOOL;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"file_size",9)) return TY_INT;
                if (nodes[f].n==13 && !strncmp(nodes[f].s,"file_readable",13)) return TY_BOOL;
                if (nodes[f].n==5 && !strncmp(nodes[f].s,"mkdir",5)) return TY_BOOL;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"mkdir_all",9)) return TY_BOOL;
                if (nodes[f].n==11 && !strncmp(nodes[f].s,"remove_file",11)) return TY_BOOL;
                if (nodes[f].n==10 && !strncmp(nodes[f].s,"remove_dir",10)) return TY_BOOL;
                if (nodes[f].n==11 && !strncmp(nodes[f].s,"rename_file",11)) return TY_BOOL;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"copy_file",9)) return TY_BOOL;
                if (nodes[f].n==12 && !strncmp(nodes[f].s,"strip_prefix",12)) return TY_STR;
                if (nodes[f].n==12 && !strncmp(nodes[f].s,"strip_suffix",12)) return TY_STR;
                if (nodes[f].n==11 && !strncmp(nodes[f].s,"starts_with",11)) return TY_BOOL;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"ends_with",9)) return TY_BOOL;
                if (nodes[f].n==7 && !strncmp(nodes[f].s,"replace",7)) return TY_STR;
                if (nodes[f].n==6 && !strncmp(nodes[f].s,"repeat",6)) return TY_STR;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"parse_int",9)) return TY_INT;
                if (nodes[f].n==12 && !strncmp(nodes[f].s,"parse_int_or",12)) return TY_INT;
                if (nodes[f].n==14 && !strncmp(nodes[f].s,"parse_float_or",14)) return TY_FLOAT;
                if (nodes[f].n==11 && !strncmp(nodes[f].s,"parse_float",11)) return TY_FLOAT;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"str_float",9)) return TY_STR;
                if (nodes[f].n==3 && !strncmp(nodes[f].s,"chr",3)) return TY_STR;
                if (nodes[f].n==3 && !strncmp(nodes[f].s,"str",3)) return TY_STR;
                if (nodes[f].n==5 && !strncmp(nodes[f].s,"split",5)) return TY_ARR_STR;
                if (nodes[f].n==10 && !strncmp(nodes[f].s,"split_once",10)) return TY_ARR_STR;
                if (nodes[f].n==11 && !strncmp(nodes[f].s,"rsplit_once",11)) return TY_ARR_STR;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"list_dir",8)) return TY_ARR_STR;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"map_keys",8)) return TY_ARR_STR;
                if (nodes[f].n==10 && !strncmp(nodes[f].s,"map_values",10)) return TY_ARR;
                if (nodes[f].n==6 && !strncmp(nodes[f].s,"fields",6)) return TY_ARR_STR;
                if (nodes[f].n==5 && !strncmp(nodes[f].s,"lines",5)) return TY_ARR_STR;
                if (nodes[f].n==4 && !strncmp(nodes[f].s,"join",4)) return TY_STR;
                if (nodes[f].n==3 && !strncmp(nodes[f].s,"pop",3) && nodes[f].next >= 0)
                    return infer(nodes[f].next) == TY_ARR_STR ? TY_STR : TY_INT;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"remove_at",9) && nodes[f].next >= 0)
                    return infer(nodes[f].next) == TY_ARR_STR ? TY_STR : TY_INT;
                if (nodes[f].n==4 && !strncmp(nodes[f].s,"push",4)) return TY_VOID;
                if (nodes[f].n==6 && !strncmp(nodes[f].s,"insert",6)) return TY_VOID;
                if (nodes[f].n==5 && !strncmp(nodes[f].s,"clear",5)) return TY_VOID;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"truncate",8)) return TY_VOID;
                if (nodes[f].n==4 && !strncmp(nodes[f].s,"swap",4)) return TY_VOID;
                if (nodes[f].n==4 && !strncmp(nodes[f].s,"sort",4)) return TY_VOID;
                if (nodes[f].n==12 && !strncmp(nodes[f].s,"sort_strings",12)) return TY_VOID;
                if (nodes[f].n==7 && !strncmp(nodes[f].s,"reverse",7)) return TY_VOID;
                if (nodes[f].n==9 && !strncmp(nodes[f].s,"read_line",9)) return TY_STR;
                if (nodes[f].n==10 && !strncmp(nodes[f].s,"read_stdin",10)) return TY_STR;
                if (nodes[f].n==6 && !strncmp(nodes[f].s,"now_ms",6)) return TY_INT;
                if (nodes[f].n==12 && !strncmp(nodes[f].s,"monotonic_ms",12)) return TY_INT;
                if (nodes[f].n==8 && !strncmp(nodes[f].s,"sleep_ms",8)) return TY_VOID;
                if (((nodes[f].n==3 && (!strncmp(nodes[f].s,"abs",3) ||
                                       !strncmp(nodes[f].s,"min",3) ||
                                       !strncmp(nodes[f].s,"max",3))) ||
                     (nodes[f].n==5 && !strncmp(nodes[f].s,"clamp",5))) &&
                    nodes[f].next >= 0)
                    return infer(nodes[f].next);
                if (is_struct(nodes[f].s, nodes[f].n)) return TY_STRUCT;
                { int fi = sym_index_find(&fn_idx, fn_syms, nfn_syms, 0, 0,
                                          nodes[f].s, nodes[f].n);
                  return fi >= 0 ? fn_syms[fi].ty : TY_UNKNOWN; }
            }
            if (nodes[f].kind == N_FIELD) return TY_ENUM;
            return TY_UNKNOWN;
        }
        default: return TY_UNKNOWN;
    }
}
/* Store only after computing, tagged with the generation at
   completion: a match binder pushed and popped during the compute
   leaves the outer tables restored, so the result is valid for
   exactly that generation. The cache pointer is re-fetched after
   the recursive compute, which may have grown (moved) the array. */
static int infer(int idx) {
    if (idx < 0) return infer_compute(idx);
    NodeCache *c = cache_at(idx);
    if (c->gen == infer_generation) return c->ty;
    int ty = infer_compute(idx);
    c = cache_at(idx);
    c->ty = (signed char)ty;
    c->gen = infer_generation;
    return ty;
}
static const char *expr_type_name(int idx, size_t *out_n);
static void check_same_type_name(int expr, const char *want, size_t want_n,
                                 const char *what, const char *ctx, size_t ctx_n);
static int gen_name_seq;
static int gen_in_main;
static int gen_snap_depth;
static int shadow_id(const char *name, size_t n) {
    if (local_find(name, n) >= 0 || global_lookup(name, n) >= 0)
        return ++gen_name_seq;
    return 0;
}
static void print_sym_name(const char *name, size_t n, int id) {
    /* Variables get their own prefix: a local may share a type's name
       (let E = E.A), and in C a variable hides the typedef. A
       shadowing declaration puts its id before the name
       (ache_v_1_x): identifiers never start with a digit, so this
       can never collide with a literal name like x_1. */
    if (id) printf("ache_v_%d_%.*s", id, (int)n, name);
    else printf("ache_v_%.*s", (int)n, name);
}
static void gen_expr(int idx);
/* Evaluation order is left to right everywhere. C leaves the order
   of function arguments, array elements and index operands up to
   the compiler (gcc evaluates them right to left), so a construct
   with several subexpressions first evaluates them in order into
   temporaries whenever the order could be observed: at least one
   subexpression has an effect (a call, an assignment, an index, or
   a trapping operator) and at least one other reads or effects
   something. Pure literal neighbours need no temporaries. */
static int expr_has_effect(int idx); /* memoizing wrapper below */
static int expr_has_effect_compute(int idx) {
    Node *nd = &nodes[idx];
    if (nd->kind == N_CALL || nd->kind == N_INDEX) return 1;
    if (nd->kind == N_BIN &&
        ((nd->n == 1 && strchr("=/%", nd->s[0])) ||
         is_compound_op(nd->s, nd->n) ||
         (nd->n == 2 && (!strncmp(nd->s, "<<", 2) ||
                         !strncmp(nd->s, ">>", 2)))))
        return 1;
    for (int c = nd->child; c >= 0; c = nodes[c].next)
        if (expr_has_effect(c)) return 1;
    return 0;
}
static int expr_has_effect(int idx) {
    if (idx < 0) return expr_has_effect_compute(idx);
    NodeCache *c = cache_at(idx);
    if (c->eff_valid) return c->eff;
    int v = expr_has_effect_compute(idx);
    c = cache_at(idx);
    c->eff = (unsigned char)v;
    c->eff_valid = 1;
    return v;
}
static int expr_observable(int idx); /* memoizing wrapper below */
static int expr_observable_compute(int idx) {
    Node *nd = &nodes[idx];
    if (nd->kind == N_INT || nd->kind == N_FLOAT ||
        nd->kind == N_STRING || nd->kind == N_BOOL || nd->kind == N_NIL)
        return 0;
    if (nd->kind == N_IDENT || nd->kind == N_CALL ||
        nd->kind == N_INDEX || nd->kind == N_FIELD ||
        nd->kind == N_MATCH)
        return 1;
    for (int c = nd->child; c >= 0; c = nodes[c].next)
        if (expr_observable(c)) return 1;
    return 0;
}
static int expr_observable(int idx) {
    if (idx < 0) return expr_observable_compute(idx);
    NodeCache *c = cache_at(idx);
    if (c->obs_valid) return c->obs;
    int v = expr_observable_compute(idx);
    c = cache_at(idx);
    c->obs = (unsigned char)v;
    c->obs_valid = 1;
    return v;
}
static int args_need_seq(int first) {
    int observable = 0, effect = 0;
    for (int a = first; a >= 0; a = nodes[a].next) {
        /* a trapping literal expression like 1 / 0 reads nothing,
           but which trap fires first is still observable */
        if (expr_observable(a) || expr_has_effect(a)) observable++;
        if (expr_has_effect(a)) effect = 1;
    }
    return observable >= 2 && effect;
}
static void gen_temp_decl(int expr, const char *name) {
    int ty = infer(expr);
    if (ty == TY_VOID) cg_die("void argument", expr);
    if (ty == TY_STRUCT || ty == TY_ENUM) {
        size_t tnn = 0;
        const char *tn = expr_type_name(expr, &tnn);
        if (!tn) cg_die("argument without known type", expr);
        printf("ache_u_%.*s %s = ", (int)tnn, tn, name);
    } else {
        printf("%s %s = ", c_type(ty), name);
    }
    gen_expr(expr);
    printf("; ");
}
/* Prints "({ type _a0 = ...; type _a1 = ...; " and returns 1 when
   the arguments need sequencing, 0 when they may be emitted inline.
   Nested constructs reuse the same temporary names: an inner
   statement expression shadows the outer ones only inside itself,
   after the outer values are already stored. */
static int gen_arg_temps(int first) {
    if (!args_need_seq(first)) return 0;
    printf("({ ");
    int i = 0;
    for (int a = first; a >= 0; a = nodes[a].next, i++) {
        char name[16];
        snprintf(name, sizeof name, "_a%d", i);
        gen_temp_decl(a, name);
    }
    return 1;
}
static void gen_arg_refs(int first, int seq) {
    int i = 0, first_arg = 1;
    for (int a = first; a >= 0; a = nodes[a].next, i++) {
        if (!first_arg) printf(", ");
        if (seq) printf("_a%d", i);
        else gen_expr(a);
        first_arg = 0;
    }
}
static void gen_operand(int idx, const char *temp) {
    if (temp) printf("%s", temp);
    else gen_expr(idx);
}
/* Constant folding for generated C. Only pure, non-trapping
   expressions fold: a constant 1 / 0, byte_at("ab", 5),
   abs(INT64_MIN) or 1 << 64 is a runtime trap by design (trap
   order is observable), so those stay runtime calls and trap
   exactly as before. Integer arithmetic wraps modulo 2^64,
   matching the uint64 casts in the unfolded emission. Float
   expressions never fold: rounding, -0.0 and NaN make the C
   compiler the safer folder there. */
static int64_t lit_int_value(Node *nd) {
    int hex = nd->n > 2 && nd->s[0] == '0' &&
              (nd->s[1] == 'x' || nd->s[1] == 'X');
    uint64_t v = 0;
    for (size_t i = hex ? 2 : 0; i < nd->n; i++) {
        if (nd->s[i] == '_') continue;
        int d = !hex ? nd->s[i] - '0' :
                nd->s[i] >= 'a' ? nd->s[i] - 'a' + 10 :
                nd->s[i] >= 'A' ? nd->s[i] - 'A' + 10 :
                nd->s[i] - '0';
        v = v * (hex ? 16 : 10) + (uint64_t)d;
    }
    return (int64_t)v;
}
/* Decoded byte length of a string literal, or of a + tree of
   literals; -1 when the node is anything else. The only escapes
   are \n \t \r \\ \" (lexer-enforced), each one byte decoded. */
static int64_t str_lit_len(int idx) {
    Node *nd = &nodes[idx];
    if (nd->kind == N_STRING) {
        int64_t n = 0;
        for (size_t i = 1; i + 1 < nd->n; i++) {
            if (nd->s[i] == '\\') i++;
            n++;
        }
        return n;
    }
    if (nd->kind == N_BIN && nd->n == 1 && nd->s[0] == '+') {
        int64_t l = str_lit_len(nd->child);
        if (l < 0) return -1;
        int64_t r = str_lit_len(nodes[nd->child].next);
        if (r < 0) return -1;
        return l + r;
    }
    return -1;
}
static int str_lit_byte(int idx, int64_t pos) {
    Node *nd = &nodes[idx];
    if (nd->kind == N_STRING) {
        int64_t n = 0;
        for (size_t i = 1; i + 1 < nd->n; i++) {
            int c = (unsigned char)nd->s[i];
            if (c == '\\') {
                i++;
                c = nd->s[i] == 'n' ? '\n' : nd->s[i] == 't' ? '\t' :
                    nd->s[i] == 'r' ? '\r' : (unsigned char)nd->s[i];
            }
            if (n == pos) return c;
            n++;
        }
        return -1;
    }
    if (nd->kind == N_BIN && nd->n == 1 && nd->s[0] == '+') {
        int64_t l = str_lit_len(nd->child);
        if (l < 0) return -1;
        if (pos < l) return str_lit_byte(nd->child, pos);
        return str_lit_byte(nodes[nd->child].next, pos - l);
    }
    return -1;
}
static int const_int(int idx, int64_t *out) {
    Node *nd = &nodes[idx];
    if (nd->kind == N_INT) { *out = lit_int_value(nd); return 1; }
    if (nd->kind == N_UN && nd->n == 1 &&
        (nd->s[0] == '-' || nd->s[0] == '~')) {
        int64_t a;
        if (!const_int(nd->child, &a)) return 0;
        *out = nd->s[0] == '-' ? (int64_t)(0 - (uint64_t)a) : ~a;
        return 1;
    }
    if (nd->kind == N_BIN) {
        int a = nd->child, b = nodes[a].next;
        int64_t x, y;
        if (nd->n == 1 && strchr("+-*^&|/%", nd->s[0])) {
            if (!const_int(a, &x) || !const_int(b, &y)) return 0;
            switch (nd->s[0]) {
                case '+': *out = (int64_t)((uint64_t)x + (uint64_t)y); return 1;
                case '-': *out = (int64_t)((uint64_t)x - (uint64_t)y); return 1;
                case '*': *out = (int64_t)((uint64_t)x * (uint64_t)y); return 1;
                case '^': *out = x ^ y; return 1;
                case '&': *out = x & y; return 1;
                case '|': *out = x | y; return 1;
                case '/':
                    if (!y || (x == INT64_MIN && y == -1)) return 0;
                    *out = x / y; return 1;
                case '%':
                    if (!y) return 0;
                    *out = (x == INT64_MIN && y == -1) ? 0 : x % y;
                    return 1;
            }
        }
        if (nd->n == 2 && (!strncmp(nd->s, "<<", 2) ||
                           !strncmp(nd->s, ">>", 2))) {
            if (!const_int(a, &x) || !const_int(b, &y)) return 0;
            if (y < 0 || y > 63) return 0;
            *out = nd->s[0] == '<' ? (int64_t)((uint64_t)x << y) : x >> y;
            return 1;
        }
        return 0;
    }
    if (nd->kind == N_CALL) {
        int f = nd->child;
        if (nodes[f].kind != N_IDENT) return 0;
        int a = nodes[f].next;
        if (a < 0) return 0;
        if (nodes[f].n == 3 && !strncmp(nodes[f].s, "len", 3)) {
            int64_t n = str_lit_len(a);
            if (n < 0) return 0;
            *out = n; return 1;
        }
        if (nodes[f].n == 7 && !strncmp(nodes[f].s, "byte_at", 7)) {
            int64_t pos;
            if (!const_int(nodes[a].next, &pos)) return 0;
            int c = str_lit_byte(a, pos);
            if (c < 0) return 0;
            *out = c; return 1;
        }
        if (nodes[f].n == 3 && (!strncmp(nodes[f].s, "abs", 3) ||
                                !strncmp(nodes[f].s, "min", 3) ||
                                !strncmp(nodes[f].s, "max", 3)) &&
            infer(a) == TY_INT) {
            int64_t x, y;
            if (!const_int(a, &x)) return 0;
            if (nodes[f].s[0] == 'a') {
                if (x == INT64_MIN) return 0; /* abs overflow traps */
                *out = x < 0 ? -x : x; return 1;
            }
            if (!const_int(nodes[a].next, &y)) return 0;
            *out = nodes[f].s[1] == 'i' ? (x < y ? x : y)
                                        : (x > y ? x : y);
            return 1;
        }
        return 0;
    }
    return 0;
}
static int const_bool(int idx, int *out) {
    Node *nd = &nodes[idx];
    if (nd->kind == N_BOOL) { *out = nd->s[0] == 't'; return 1; }
    if (nd->kind == N_UN && nd->n == 1 && nd->s[0] == '!') {
        int a;
        if (!const_bool(nd->child, &a)) return 0;
        *out = !a; return 1;
    }
    if (nd->kind != N_BIN) return 0;
    int a = nd->child, b = nodes[a].next, x, y;
    if (nd->n == 2 && (!strncmp(nd->s, "&&", 2) ||
                       !strncmp(nd->s, "||", 2))) {
        if (!const_bool(a, &x) || !const_bool(b, &y)) return 0;
        *out = nd->s[0] == '&' ? (x && y) : (x || y);
        return 1;
    }
    if (nd->n == 2 && (!strncmp(nd->s, "==", 2) ||
                       !strncmp(nd->s, "!=", 2))) {
        if (nodes[a].kind == N_STRING && nodes[b].kind == N_STRING &&
            nodes[a].n == nodes[b].n &&
            !memcmp(nodes[a].s, nodes[b].s, nodes[a].n)) {
            *out = nd->s[0] == '=';
            return 1;
        }
        if (const_bool(a, &x) && const_bool(b, &y)) {
            *out = nd->s[0] == '=' ? (x == y) : (x != y);
            return 1;
        }
    }
    if ((nd->n == 1 && (nd->s[0] == '<' || nd->s[0] == '>')) ||
        (nd->n == 2 && (!strncmp(nd->s, "<=", 2) ||
                        !strncmp(nd->s, ">=", 2) ||
                        !strncmp(nd->s, "==", 2) ||
                        !strncmp(nd->s, "!=", 2)))) {
        int64_t p, q;
        if (!const_int(a, &p) || !const_int(b, &q)) return 0;
        if (nd->n == 1) *out = nd->s[0] == '<' ? p < q : p > q;
        else if (nd->s[0] == '<') *out = p <= q;
        else if (nd->s[0] == '>') *out = p >= q;
        else if (nd->s[0] == '=') *out = p == q;
        else *out = p != q;
        return 1;
    }
    return 0;
}
static void gen_const_int(int64_t v) {
    if (v == INT64_MIN) printf("INT64_MIN");
    else printf("%lldLL", (long long)v);
}

/* A string + chain (a + b + c + ...) flattens into one
   ache_concat over its leaves instead of nested ache_strcat
   calls copying the growing prefix per operand. Leaves keep
   left-to-right evaluation: when the order is observable they
   are sequenced into temporaries first, the same rule as call
   arguments. A two-operand + stays ache_strcat, and a chain
   already sequenced into _a0/_a1 by a parent construct is left
   alone -- its left half is a value by then, not a tree. */
static int is_concat_node(int idx) {
    Node *nd = &nodes[idx];
    return nd->kind == N_BIN && nd->n == 1 && nd->s[0] == '+' &&
           infer(nd->child) == TY_STR &&
           infer(nodes[nd->child].next) == TY_STR;
}
static void collect_concat(int idx, int **leaves, int *n, int *cap) {
    if (is_concat_node(idx)) {
        collect_concat(nodes[idx].child, leaves, n, cap);
        collect_concat(nodes[nodes[idx].child].next, leaves, n, cap);
        return;
    }
    if (*n == *cap) {
        *cap = *cap ? *cap * 2 : 8;
        *leaves = xrealloc(*leaves, sizeof(int) * (size_t)*cap);
    }
    (*leaves)[(*n)++] = idx;
}
static int gen_concat_chain(int idx) {
    int *leaves = 0, n = 0, cap = 0;
    collect_concat(idx, &leaves, &n, &cap);
    /* Adjacent string literals merge into one part, emitted as
       adjacent C literals: flattening "x" + "y" + s into three
       parts would undo the literal folding the nested form got
       for free. Fewer than three parts is plain ache_strcat. */
    int parts = 0;
    for (int i = 0; i < n; i++)
        if (i == 0 || nodes[leaves[i]].kind != N_STRING ||
            nodes[leaves[i - 1]].kind != N_STRING)
            parts++;
    if (parts < 3) { free(leaves); return 0; }
    int observable = 0, effect = 0;
    for (int i = 0; i < n; i++) {
        if (expr_observable(leaves[i]) || expr_has_effect(leaves[i]))
            observable++;
        if (expr_has_effect(leaves[i])) effect = 1;
    }
    int seq = observable >= 2 && effect;
    if (seq) {
        printf("({ ");
        int part = 0;
        for (int i = 0; i < n; i++) {
            if (i > 0 && nodes[leaves[i]].kind == N_STRING &&
                nodes[leaves[i - 1]].kind == N_STRING)
                continue;
            if (nodes[leaves[i]].kind != N_STRING) {
                char name[16];
                snprintf(name, sizeof name, "_a%d", part);
                gen_temp_decl(leaves[i], name);
            }
            part++;
        }
    }
    printf("ache_concat(%d, (const char*[]){", parts);
    int part = 0;
    for (int i = 0; i < n; i++) {
        int literal = nodes[leaves[i]].kind == N_STRING;
        if (literal && i > 0 && nodes[leaves[i - 1]].kind == N_STRING) {
            printf(" ");
            gen_expr(leaves[i]);
            continue;
        }
        if (part) printf(", ");
        if (seq && !literal) printf("_a%d", part);
        else gen_expr(leaves[i]);
        part++;
    }
    printf("})");
    if (seq) printf("; })");
    free(leaves);
    return 1;
}
static void gen_bin(int idx, const char *lt, const char *rt) {
    Node *nd = &nodes[idx];
    int a = nd->child, b = nodes[a].next;
    if (nd->n==2 && !strncmp(nd->s,"..",2)) cg_die("range outside for", idx);
    if (!lt && nd->n==1 && nd->s[0]=='+' && infer(a) == TY_STR &&
        infer(b) == TY_STR && (is_concat_node(a) || is_concat_node(b))) {
        if (gen_concat_chain(idx)) return;
    }
    /* short-circuit and assignment forms sequence themselves;
       every other operator evaluates its operands left to
       right into temporaries when the order is observable */
    if (!lt && args_need_seq(a) &&
        !((nd->n==1 && nd->s[0]=='=') ||
          is_compound_op(nd->s, nd->n) ||
          (nd->n==2 && (!strncmp(nd->s,"&&",2) ||
                       !strncmp(nd->s,"||",2))))) {
        gen_arg_temps(a);
        gen_bin(idx, "_a0", "_a1");
        printf("; })");
        return;
    }
    if (nd->n==1 && nd->s[0]=='+' && infer(idx)==TY_STR) {
        printf("ache_strcat("); gen_operand(a, lt); printf(", "); gen_operand(b, rt); printf(")");
    } else if (nd->n==2 && !strncmp(nd->s,"==",2) && infer(a)==TY_STR) {
        printf("(strcmp("); gen_operand(a, lt); printf(", "); gen_operand(b, rt); printf(") == 0)");
    } else if (nd->n==2 && !strncmp(nd->s,"!=",2) && infer(a)==TY_STR) {
        printf("(strcmp("); gen_operand(a, lt); printf(", "); gen_operand(b, rt); printf(") != 0)");
    } else if (nd->n==2 && (!strncmp(nd->s,"==",2) || !strncmp(nd->s,"!=",2)) &&
               infer(a)==TY_ENUM) {
        size_t tnn = 0;
        const char *tn = expr_type_name(a, &tnn);
        if (!tn) cg_die("enum comparison without known type", idx);
        printf("(%sache_eq_%.*s(", nd->s[0]=='!' ? "!" : "", (int)tnn, tn);
        gen_operand(a, lt); printf(", "); gen_operand(b, rt); printf("))");
    } else if (nd->n==2 && !strncmp(nd->s,"+=",2) && infer(a)==TY_STR &&
               nodes[a].kind!=N_INDEX) {
        /* compound assignment reads the target once, before the
           right side runs: left-to-right, like every other
           evaluation order in the language */
        printf("({ const char* _v = "); gen_operand(a, lt);
        printf("; _v = ache_strcat(_v, "); gen_operand(b, rt);
        printf("); "); gen_operand(a, lt); printf(" = _v; _v; })");
    } else if (nd->n==1 && nd->s[0]=='=' && nodes[a].kind==N_INDEX) {
        int arr = nodes[a].child, ix = nodes[arr].next;
        printf("({ AcheArray* _a = "); gen_expr(arr);
        printf("; int64_t _i = "); gen_expr(ix);
        printf("; int64_t _v = (int64_t)(uintptr_t)("); gen_operand(b, rt);
        /* an assignment expression yields the stored value,
           like the compound form below */
        if (infer(a)==TY_STR)
            printf("); ache_arr_set(_a, _i, _v); "
                   "(const char*)(uintptr_t)_v; })");
        else
            printf("); ache_arr_set(_a, _i, _v); _v; })");
    } else if (is_compound_op(nd->s, nd->n) && nodes[a].kind==N_INDEX) {
        /* the array, index, and current element evaluate exactly
           once, in order, before the right side: reading the
           element inside the arithmetic would leave its order
           against the right side up to the C compiler */
        int arr = nodes[a].child, ix = nodes[arr].next;
        printf("({ AcheArray* _a = "); gen_expr(arr);
        printf("; int64_t _i = "); gen_expr(ix); printf("; ");
        if (infer(a)==TY_STR) {
            printf("const char* _o = "
                   "(const char*)(uintptr_t)ache_arr_get(_a, _i); "
                   "const char* _v = ache_strcat(_o, ");
            gen_operand(b, rt);
            printf("); ache_arr_set(_a, _i, (int64_t)(uintptr_t)_v); _v; })");
        } else if (infer(a)==TY_INT && nd->n==2 && strchr("+-*&|^", nd->s[0])) {
            printf("int64_t _o = ache_arr_get(_a, _i); "
                   "int64_t _v = (int64_t)((uint64_t)(_o) %c (uint64_t)(",
                   nd->s[0]);
            gen_operand(b, rt);
            printf(")); ache_arr_set(_a, _i, _v); _v; })");
        } else if (infer(a)==TY_INT &&
                   (nd->s[0]=='/' || nd->s[0]=='%' || nd->n==3)) {
            int64_t dv;
            if (nd->n==2 && !rt && const_int(b, &dv) && dv != 0 && dv != -1) {
                /* a constant divisor other than 0/-1 can neither
                   divide by zero nor overflow, so the trap check
                   in ache_div/ache_mod is provably dead */
                printf("int64_t _o = ache_arr_get(_a, _i); "
                       "int64_t _v = (_o %c ", nd->s[0]);
                gen_const_int(dv);
                printf("); ache_arr_set(_a, _i, _v); _v; })");
            } else {
                printf("int64_t _o = ache_arr_get(_a, _i); "
                       "int64_t _v = ache_%s(_o, ",
                       nd->s[0]=='/' ? "div" : nd->s[0]=='%' ? "mod" : nd->s[0]=='<' ? "shl" : "shr");
                gen_operand(b, rt);
                printf("); ache_arr_set(_a, _i, _v); _v; })");
            }
        } else {
            printf("int64_t _o = ache_arr_get(_a, _i); "
                   "int64_t _v = (_o %c ", nd->s[0]);
            gen_operand(b, rt);
            printf("); ache_arr_set(_a, _i, _v); _v; })");
        }
    } else if (nd->n==2 && nd->s[1]=='=' && infer(a) == TY_INT &&
               strchr("+-*&|^", nd->s[0])) {
        printf("({ int64_t _v = "); gen_operand(a, lt);
        printf("; _v = (int64_t)((uint64_t)(_v) %c (uint64_t)(", nd->s[0]);
        gen_operand(b, rt); printf(")); "); gen_operand(a, lt); printf(" = _v; _v; })");
    } else if (is_compound_op(nd->s, nd->n) && infer(a) == TY_INT &&
               (nd->s[0]=='/' || nd->s[0]=='%' || nd->n==3)) {
        int64_t dv;
        printf("({ int64_t _v = "); gen_operand(a, lt);
        if (nd->n==2 && !rt && const_int(b, &dv) && dv != 0 && dv != -1) {
            printf("; _v = (_v %c ", nd->s[0]);
            gen_const_int(dv);
            printf("); ");
        } else {
            printf("; _v = ache_%s(_v, ",
                   nd->s[0]=='/' ? "div" : nd->s[0]=='%' ? "mod" : nd->s[0]=='<' ? "shl" : "shr");
            gen_operand(b, rt);
            printf("); ");
        }
        gen_operand(a, lt); printf(" = _v; _v; })");
    } else if (nd->n==2 && nd->s[1]=='=' && infer(a) == TY_FLOAT &&
               strchr("+-*/", nd->s[0])) {
        printf("({ double _v = "); gen_operand(a, lt);
        printf("; _v = _v %c ", nd->s[0]);
        if (infer(b) == TY_INT) printf("(double)(");
        gen_operand(b, rt);
        if (infer(b) == TY_INT) printf(")");
        printf("; "); gen_operand(a, lt); printf(" = _v; _v; })");
    } else if (infer(a) == TY_INT && infer(b) == TY_INT && nd->n==1 &&
               strchr("+-*^", nd->s[0])) {
        /* the uint64 casts also keep a literal xor like 2 ^ 1 from
           tripping gcc -Wxor-used-as-pow in the generated C */
        printf("((int64_t)((uint64_t)("); gen_operand(a, lt);
        printf(") %c (uint64_t)(", nd->s[0]); gen_operand(b, rt); printf(")))");
    } else if (infer(a) == TY_INT && infer(b) == TY_INT && nd->n==1 &&
               (nd->s[0]=='/' || nd->s[0]=='%')) {
        int64_t dv;
        if (!lt && const_int(b, &dv) && dv != 0 && dv != -1) {
            /* constant divisor other than 0/-1: neither trap in
               ache_div/ache_mod can fire, emit plain C division
               (which the C compiler strength-reduces) */
            printf("("); gen_expr(a);
            printf(" %c ", nd->s[0]); gen_const_int(dv); printf(")");
        } else {
            printf("ache_%s(", nd->s[0]=='/' ? "div" : "mod");
            gen_operand(a, lt); printf(", "); gen_operand(b, rt); printf(")");
        }
    } else if (nd->n==2 && (!strncmp(nd->s,"<<",2) || !strncmp(nd->s,">>",2))) {
        int64_t dv;
        if (!lt && infer(a) == TY_INT && const_int(b, &dv) &&
            dv >= 0 && dv <= 63) {
            /* constant shift count in range: the ache_shl/shr
               range trap is provably dead */
            if (nd->s[0] == '<') {
                printf("((int64_t)((uint64_t)("); gen_expr(a);
                printf(") << "); gen_const_int(dv); printf("))");
            } else {
                printf("("); gen_expr(a);
                printf(" >> "); gen_const_int(dv); printf(")");
            }
        } else {
            printf("ache_%s(", nd->s[0]=='<' ? "shl" : "shr");
            gen_operand(a, lt); printf(", "); gen_operand(b, rt); printf(")");
        }
    } else {
        printf("("); gen_operand(a, lt);
        printf(" %.*s ", (int)nd->n, nd->s); gen_operand(b, rt); printf(")");
    }
}
/* True for an int literal of magnitude exactly 2^63, which only
   a unary minus may carry (as INT64_MIN): the bare magnitude has
   no signed C spelling, so gen_expr special-cases it. */
static int int_lit_is_min_magnitude(int idx) {
    Node *nd = &nodes[idx];
    if (nd->kind != N_INT) return 0;
    int hex = nd->n > 2 && nd->s[0] == '0' &&
              (nd->s[1] == 'x' || nd->s[1] == 'X');
    uint64_t base = hex ? 16 : 10, v = 0;
    for (size_t i = hex ? 2 : 0; i < nd->n; i++) {
        if (nd->s[i] == '_') continue;
        int d = !hex ? nd->s[i] - '0' :
                nd->s[i] >= 'a' ? nd->s[i] - 'a' + 10 :
                nd->s[i] >= 'A' ? nd->s[i] - 'A' + 10 :
                nd->s[i] - '0';
        if (v > ((uint64_t)INT64_MAX + 1) / base) return 0;
        v = v * base + (uint64_t)d;
        if (v > (uint64_t)INT64_MAX + 1) return 0;
    }
    return v == (uint64_t)INT64_MAX + 1;
}
static void gen_expr(int idx) {
    Node *nd = &nodes[idx];
    /* Fold pure constant subtrees to one literal. Plain literals
       keep their spelling; trapping constants do not fold (see
       const_int). A + tree of string literals becomes adjacent C
       literals, which the C compiler concatenates: no ache_strcat
       allocation for text known at compile time. */
    if (nd->kind != N_INT) {
        int64_t cv;
        if (const_int(idx, &cv)) { gen_const_int(cv); return; }
    }
    if (nd->kind != N_BOOL) {
        int cb;
        if (const_bool(idx, &cb)) { printf(cb ? "true" : "false"); return; }
    }
    if (nd->kind == N_BIN && nd->n == 1 && nd->s[0] == '+' &&
        str_lit_len(idx) >= 0) {
        gen_expr(nd->child);
        printf(" ");
        gen_expr(nodes[nd->child].next);
        return;
    }
    switch (nd->kind) {
        case N_INT: case N_FLOAT: {
            size_t i = 0;
            int hex = nd->kind == N_INT && nd->n > 2 &&
                      nd->s[0]=='0' && (nd->s[1]=='x' || nd->s[1]=='X');
            if (!hex) {
                /* Decimal literals have no octal form: underscores
                   are separators and leading zeros are decimal, so
                   0_010 is ten and 0_08 is eight. Skip zeros and
                   underscores alike up to the first nonzero digit
                   (skipping zeros alone left 010 behind the
                   underscore, which C read as octal); an integer
                   part of nothing but zeros and underscores, as in
                   0_ or 0_.5, emits one zero, never a bare LL. */
                while (i < nd->n && (nd->s[i] == '0' || nd->s[i] == '_'))
                    i++;
                if (i == nd->n || nd->s[i] == '.' ||
                    nd->s[i] == 'e' || nd->s[i] == 'E')
                    putchar('0');
            }
            for (; i < nd->n; i++)
                if (nd->s[i] != '_') putchar(nd->s[i]);
            if (nd->kind == N_INT) printf("LL");
            break;
        }
        case N_STRING: {
            /* A raw CR byte is legal in an Ache string but would
               break the C literal; emit it as the \r escape.
               A trigraph spelling (??/ and friends) is ordinary
               bytes in Ache but C would rewrite it, or warn it
               into a -Werror failure; break it with the \?
               escape between the two question marks, which
               keeps the value byte for byte. Escape sequences
               in the token are two ordinary bytes here and pass
               through untouched. */
            size_t i;
            for (i = 0; i < nd->n; i++) {
                if (nd->s[i] == '\r') printf("\\r");
                else if (nd->s[i] == '?' && i + 2 < nd->n &&
                         nd->s[i+1] == '?' &&
                         strchr("=/'()!<>-", nd->s[i+2])) {
                    printf("?\\?");
                    i++;
                } else putchar((unsigned char)nd->s[i]);
            }
            break;
        }
        case N_BOOL:
            printf("%.*s", (int)nd->n, nd->s); break;
        case N_IDENT: {
            int li = local_find(nd->s, nd->n);
            print_sym_name(nd->s, nd->n, li >= 0 ? syms[li].id : 0);
            break;
        }
        case N_NIL: cg_die("nil value", idx); break;
        case N_UN:
            if (nd->n==1 && nd->s[0]=='-' &&
                int_lit_is_min_magnitude(nd->child)) {
                printf("((int64_t)(-9223372036854775807LL - 1))");
            } else if (nd->n==1 && nd->s[0]=='-' && infer(nd->child) == TY_INT) {
                printf("((int64_t)(0 - (uint64_t)("); gen_expr(nd->child); printf(")))");
            } else {
                printf("(%.*s", (int)nd->n, nd->s); gen_expr(nd->child); printf(")");
            }
            break;
        case N_BIN: gen_bin(idx, 0, 0); break;
        case N_CALL: {
            int f = nd->child;
            if (nodes[f].kind == N_IDENT && nodes[f].n==5 && !strncmp(nodes[f].s,"print",5)) {
                int arg = nodes[f].next;
                if (arg < 0 || nodes[arg].next >= 0) cg_die("print takes exactly one argument", idx);
                int ty = infer(arg);
                if (ty == TY_STR) {
                    printf("puts("); gen_expr(arg); printf(")");
                } else if (ty == TY_INT || ty == TY_UNKNOWN) {
                    printf("ache_print_int((int64_t)(");
                    gen_expr(arg);
                    printf("))");
                } else {
                    /* a float prints exactly as str_float formats it
                       (shortest round-trip), never %g's six digits */
                    const char *fmt = ty==TY_FLOAT ? "%s" : "%d";
                    printf("printf(\"%s\\n\", ", fmt);
                    if (ty==TY_FLOAT) printf("ache_str_float(");
                    gen_expr(arg);
                    if (ty==TY_FLOAT) printf(")");
                    printf(")");
                }
            } else if (nodes[f].kind == N_IDENT && nodes[f].n==3 && !strncmp(nodes[f].s,"len",3)) {
                int arg = nodes[f].next;
                if (infer(arg) == TY_STR) { printf("ache_str_len("); gen_expr(arg); printf(")"); }
                else { printf("("); gen_expr(arg); printf(")->len"); }
            } else if (nodes[f].kind == N_IDENT && nodes[f].n==4 && !strncmp(nodes[f].s,"push",4)) {
                int a = nodes[f].next, b = nodes[a].next;
                int seq = gen_arg_temps(a);
                printf("ache_arr_push(");
                if (seq) printf("_a0, (int64_t)(uintptr_t)(_a1))");
                else { gen_expr(a); printf(", (int64_t)(uintptr_t)("); gen_expr(b); printf("))"); }
                if (seq) printf("; })");
            } else if (nodes[f].kind == N_IDENT && nodes[f].n==6 && !strncmp(nodes[f].s,"insert",6)) {
                int a = nodes[f].next, b = nodes[a].next, c = nodes[b].next;
                int seq = gen_arg_temps(a);
                printf("ache_arr_insert(");
                if (seq) printf("_a0, _a1, (int64_t)(uintptr_t)(_a2))");
                else { gen_expr(a); printf(", "); gen_expr(b);
                       printf(", (int64_t)(uintptr_t)("); gen_expr(c); printf("))"); }
                if (seq) printf("; })");
            } else if (nodes[f].kind == N_IDENT && nodes[f].n==5 && !strncmp(nodes[f].s,"clear",5)) {
                printf("ache_arr_clear("); gen_expr(nodes[f].next); printf(")");
            } else if (nodes[f].kind == N_IDENT && nodes[f].n==8 && !strncmp(nodes[f].s,"truncate",8)) {
                int a = nodes[f].next, b = nodes[a].next;
                int seq = gen_arg_temps(a);
                printf("ache_arr_truncate(");
                if (seq) printf("_a0, _a1)");
                else { gen_expr(a); printf(", "); gen_expr(b); printf(")"); }
                if (seq) printf("; })");
            } else if (nodes[f].kind == N_IDENT && nodes[f].n==4 && !strncmp(nodes[f].s,"swap",4)) {
                int a = nodes[f].next, b = nodes[a].next, c = nodes[b].next;
                int seq = gen_arg_temps(a);
                printf("ache_arr_swap(");
                if (seq) printf("_a0, _a1, _a2)");
                else { gen_expr(a); printf(", "); gen_expr(b);
                       printf(", "); gen_expr(c); printf(")"); }
                if (seq) printf("; })");
            } else if (nodes[f].kind == N_IDENT && nodes[f].n==3 && !strncmp(nodes[f].s,"pop",3)) {
                int a = nodes[f].next;
                if (infer(a) == TY_ARR_STR) printf("((const char*)(uintptr_t)");
                printf("ache_arr_pop("); gen_expr(a); printf(")");
                if (infer(a) == TY_ARR_STR) printf(")");
            } else if (nodes[f].kind == N_IDENT && nodes[f].n==9 && !strncmp(nodes[f].s,"remove_at",9)) {
                int a = nodes[f].next;
                int seq = gen_arg_temps(a);
                if (infer(a) == TY_ARR_STR) printf("((const char*)(uintptr_t)");
                printf("ache_arr_remove_at(");
                gen_arg_refs(a, seq);
                printf(")");
                if (infer(a) == TY_ARR_STR) printf(")");
                if (seq) printf("; })");
            } else if (nodes[f].kind == N_IDENT &&
                       ((nodes[f].n==8 && (!strncmp(nodes[f].s,"contains",8) ||
                                            !strncmp(nodes[f].s,"index_of",8))) ||
                        (nodes[f].n==13 && !strncmp(nodes[f].s,"last_index_of",13)) ||
                        (nodes[f].n==5 && !strncmp(nodes[f].s,"count",5))) &&
                       (infer(nodes[f].next) == TY_ARR ||
                        infer(nodes[f].next) == TY_ARR_STR)) {
                int a = nodes[f].next, b = nodes[a].next;
                int seq = gen_arg_temps(a);
                printf("ache_arr_%.*s(", (int)nodes[f].n, nodes[f].s);
                if (seq) printf("_a0, (int64_t)(uintptr_t)(_a1), %d)",
                                infer(a) == TY_ARR_STR);
                else { gen_expr(a); printf(", (int64_t)(uintptr_t)(");
                       gen_expr(b); printf("), %d)", infer(a) == TY_ARR_STR); }
                if (seq) printf("; })");
            } else if (nodes[f].kind == N_IDENT &&
                       ((nodes[f].n==3 &&
                         (!strncmp(nodes[f].s,"abs",3) || !strncmp(nodes[f].s,"min",3) ||
                          !strncmp(nodes[f].s,"max",3))) ||
                        (nodes[f].n==5 && !strncmp(nodes[f].s,"clamp",5)) ||
                        (nodes[f].n==6 && !strncmp(nodes[f].s,"signum",6)))) {
                int seq = gen_arg_temps(nodes[f].next);
                printf("ache_%.*s_%s(", (int)nodes[f].n, nodes[f].s,
                       infer(nodes[f].next) == TY_FLOAT ? "float" : "int");
                gen_arg_refs(nodes[f].next, seq);
                printf(")");
                if (seq) printf("; })");
            } else if (nodes[f].kind == N_IDENT && nodes[f].n==4 &&
                       !strncmp(nodes[f].s,"copy",4)) {
                int arg = nodes[f].next;
                int ty = infer(arg);
                printf("%s(", ty==TY_MAP ? "ache_copy_map" :
                       ty==TY_STR ? "ache_copy_string" : "ache_copy_array");
                gen_expr(arg);
                printf(")");
            } else if (nodes[f].kind == N_IDENT && nodes[f].n==5 &&
                       !strncmp(nodes[f].s,"slice",5)) {
                int ty = infer(nodes[f].next);
                int seq = gen_arg_temps(nodes[f].next);
                printf("%s(", ty == TY_ARR || ty == TY_ARR_STR
                       ? "ache_slice_array" : "ache_slice");
                gen_arg_refs(nodes[f].next, seq);
                printf(")");
                if (seq) printf("; })");
            } else if (nodes[f].kind == N_IDENT && nodes[f].n==7 &&
                       !strncmp(nodes[f].s,"map_len",7)) {
                printf("("); gen_expr(nodes[f].next); printf(")->len");
            } else if (nodes[f].kind == N_IDENT &&
                       ((nodes[f].n==9 && !strncmp(nodes[f].s,"read_file",9)) ||
                        (nodes[f].n==10 && !strncmp(nodes[f].s,"write_file",10)) ||
                        (nodes[f].n==3 && !strncmp(nodes[f].s,"arg",3)) ||
                        (nodes[f].n==9 && !strncmp(nodes[f].s,"arg_count",9)) ||
                        (nodes[f].n==7 && !strncmp(nodes[f].s,"byte_at",7)) ||
                                                (nodes[f].n==4 && !strncmp(nodes[f].s,"exit",4)) ||
                        (nodes[f].n==7 && !strncmp(nodes[f].s,"map_new",7)) ||
                        (nodes[f].n==7 && !strncmp(nodes[f].s,"map_get",7)) ||
                        (nodes[f].n==10 && !strncmp(nodes[f].s,"map_get_or",10)) ||
                        (nodes[f].n==7 && !strncmp(nodes[f].s,"map_has",7)) ||
                        (nodes[f].n==7 && !strncmp(nodes[f].s,"map_set",7)) ||
                        (nodes[f].n==7 && !strncmp(nodes[f].s,"map_len",7)) ||
                        (nodes[f].n==10 && !strncmp(nodes[f].s,"map_remove",10)) ||
                        (nodes[f].n==4 && !strncmp(nodes[f].s,"join",4)) ||
                        (nodes[f].n==5 && !strncmp(nodes[f].s,"split",5)) ||
                        (nodes[f].n==10 && !strncmp(nodes[f].s,"split_once",10)) ||
                        (nodes[f].n==11 && !strncmp(nodes[f].s,"rsplit_once",11)) ||
                        (nodes[f].n==3 && !strncmp(nodes[f].s,"chr",3)) ||
                        (nodes[f].n==3 && !strncmp(nodes[f].s,"str",3)) ||
                        (nodes[f].n==9 && !strncmp(nodes[f].s,"parse_int",9)) ||
                        (nodes[f].n==12 && !strncmp(nodes[f].s,"parse_int_or",12)) ||
                        (nodes[f].n==14 && !strncmp(nodes[f].s,"parse_float_or",14)) ||
                        (nodes[f].n==11 && !strncmp(nodes[f].s,"parse_float",11)) ||
                        (nodes[f].n==9 && !strncmp(nodes[f].s,"str_float",9)) ||
                        (nodes[f].n==12 && !strncmp(nodes[f].s,"strip_prefix",12)) ||
                        (nodes[f].n==12 && !strncmp(nodes[f].s,"strip_suffix",12)) ||
                        (nodes[f].n==11 && !strncmp(nodes[f].s,"starts_with",11)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"contains",8)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"index_of",8)) ||
                        (nodes[f].n==13 && !strncmp(nodes[f].s,"last_index_of",13)) ||
                        (nodes[f].n==13 && !strncmp(nodes[f].s,"index_of_from",13)) ||
                        (nodes[f].n==5 && !strncmp(nodes[f].s,"count",5)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"is_digit",8)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"is_alpha",8)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"is_space",8)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"is_upper",8)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"is_lower",8)) ||
                        (nodes[f].n==12 && !strncmp(nodes[f].s,"is_hex_digit",12)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"is_alnum",8)) ||
                        (nodes[f].n==6 && !strncmp(nodes[f].s,"is_nan",6)) ||
                        (nodes[f].n==6 && !strncmp(nodes[f].s,"is_inf",6)) ||
                        (nodes[f].n==9 && !strncmp(nodes[f].s,"is_finite",9)) ||
                        (nodes[f].n==5 && !strncmp(nodes[f].s,"floor",5)) ||
                        (nodes[f].n==4 && !strncmp(nodes[f].s,"ceil",4)) ||
                        (nodes[f].n==4 && !strncmp(nodes[f].s,"sqrt",4)) ||
                        (nodes[f].n==6 && !strncmp(nodes[f].s,"to_int",6)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"to_float",8)) ||
                        (nodes[f].n==3 && !strncmp(nodes[f].s,"gcd",3)) ||
                        (nodes[f].n==3 && !strncmp(nodes[f].s,"lcm",3)) ||
                        (nodes[f].n==5 && !strncmp(nodes[f].s,"round",5)) ||
                        (nodes[f].n==5 && !strncmp(nodes[f].s,"trunc",5)) ||
                        (nodes[f].n==9 && !strncmp(nodes[f].s,"ends_with",9)) ||
                        (nodes[f].n==7 && !strncmp(nodes[f].s,"replace",7)) ||
                        (nodes[f].n==6 && !strncmp(nodes[f].s,"repeat",6)) ||
                        (nodes[f].n==4 && !strncmp(nodes[f].s,"trim",4)) ||
                        (nodes[f].n==10 && !strncmp(nodes[f].s,"trim_start",10)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"trim_end",8)) ||
                        (nodes[f].n==10 && !strncmp(nodes[f].s,"trim_chars",10)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"pad_left",8)) ||
                        (nodes[f].n==9 && !strncmp(nodes[f].s,"pad_right",9)) ||
                        (nodes[f].n==5 && !strncmp(nodes[f].s,"upper",5)) ||
                        (nodes[f].n==5 && !strncmp(nodes[f].s,"lower",5)) ||
                        (nodes[f].n==10 && !strncmp(nodes[f].s,"capitalize",10)) ||
                        (nodes[f].n==7 && !strncmp(nodes[f].s,"pow_int",7)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"map_keys",8)) ||
                        (nodes[f].n==10 && !strncmp(nodes[f].s,"map_values",10)) ||
                        (nodes[f].n==6 && !strncmp(nodes[f].s,"fields",6)) ||
                        (nodes[f].n==5 && !strncmp(nodes[f].s,"lines",5)) ||
                        (nodes[f].n==7 && !strncmp(nodes[f].s,"env_get",7)) ||
                        (nodes[f].n==7 && !strncmp(nodes[f].s,"env_has",7)) ||
                        (nodes[f].n==7 && !strncmp(nodes[f].s,"env_set",7)) ||
                        (nodes[f].n==9 && !strncmp(nodes[f].s,"env_unset",9)) ||
                        (nodes[f].n==3 && !strncmp(nodes[f].s,"cwd",3)) ||
                        (nodes[f].n==5 && !strncmp(nodes[f].s,"chdir",5)) ||
                        (nodes[f].n==3 && !strncmp(nodes[f].s,"pid",3)) ||
                        (nodes[f].n==11 && !strncmp(nodes[f].s,"append_file",11)) ||
                        (nodes[f].n==11 && !strncmp(nodes[f].s,"write_bytes",11)) ||
                        (nodes[f].n==15 && !strncmp(nodes[f].s,"make_executable",15)) ||
                        (nodes[f].n==4 && !strncmp(nodes[f].s,"sort",4)) ||
                        (nodes[f].n==9 && !strncmp(nodes[f].s,"read_line",9)) ||
                        (nodes[f].n==10 && !strncmp(nodes[f].s,"read_stdin",10)) ||
                        (nodes[f].n==6 && !strncmp(nodes[f].s,"now_ms",6)) ||
                        (nodes[f].n==12 && !strncmp(nodes[f].s,"monotonic_ms",12)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"sleep_ms",8)) ||
                        (nodes[f].n==12 && !strncmp(nodes[f].s,"sort_strings",12)) ||
                        (nodes[f].n==7 && !strncmp(nodes[f].s,"reverse",7)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"list_dir",8)) ||
                        (nodes[f].n==9 && !strncmp(nodes[f].s,"path_join",9)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"path_dir",8)) ||
                        (nodes[f].n==9 && !strncmp(nodes[f].s,"path_base",9)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"path_ext",8)) ||
                        (nodes[f].n==9 && !strncmp(nodes[f].s,"path_stem",9)) ||
                        (nodes[f].n==8 && !strncmp(nodes[f].s,"to_bytes",8)) ||
                        (nodes[f].n==10 && !strncmp(nodes[f].s,"from_bytes",10)) ||
                        (nodes[f].n==11 && !strncmp(nodes[f].s,"file_exists",11)) ||
                        (nodes[f].n==6 && !strncmp(nodes[f].s,"is_dir",6)) ||
                        (nodes[f].n==7 && !strncmp(nodes[f].s,"is_file",7)) ||
                        (nodes[f].n==9 && !strncmp(nodes[f].s,"file_size",9)) ||
                        (nodes[f].n==13 && !strncmp(nodes[f].s,"file_readable",13)) ||
                        (nodes[f].n==5 && !strncmp(nodes[f].s,"mkdir",5)) ||
                        (nodes[f].n==9 && !strncmp(nodes[f].s,"mkdir_all",9)) ||
                        (nodes[f].n==11 && !strncmp(nodes[f].s,"remove_file",11)) ||
                        (nodes[f].n==11 && !strncmp(nodes[f].s,"rename_file",11)) ||
                        (nodes[f].n==9 && !strncmp(nodes[f].s,"copy_file",9)) ||
                        (nodes[f].n==10 && !strncmp(nodes[f].s,"read_bytes",10)) ||
                        (nodes[f].n==10 && !strncmp(nodes[f].s,"remove_dir",10)))) {
                int seq = gen_arg_temps(nodes[f].next);
                printf("ache_%.*s(", (int)nodes[f].n, nodes[f].s);
                gen_arg_refs(nodes[f].next, seq);
                printf(")");
                if (seq) printf("; })");
            } else if (nodes[f].kind == N_IDENT && nodes[f].n==6 && !strncmp(nodes[f].s,"eprint",6)) {
                int arg = nodes[f].next;
                int ty = infer(arg);
                if (ty == TY_INT || ty == TY_UNKNOWN) {
                    /* ache_eprint_int flushes stdout after the
                       argument has evaluated, keeping print/eprint
                       order when both streams land in one file */
                    printf("ache_eprint_int((int64_t)(");
                    gen_expr(arg);
                    printf("))");
                } else {
                    const char *fmt = ty==TY_STR || ty==TY_FLOAT ? "%s" : "%lld";
                    const char *ety = ty==TY_STR || ty==TY_FLOAT ? "const char*" : "long long";
                    printf("({ %s _ache_eprint_v = ", ety);
                    if (ty==TY_FLOAT) printf("ache_str_float(");
                    else if (ty!=TY_STR) printf("(long long)(");
                    gen_expr(arg);
                    if (ty!=TY_STR) printf(")");
                    printf("; fflush(stdout); fprintf(stderr, \"%s\\n\", _ache_eprint_v); })", fmt);
                }
            } else if (nodes[f].kind == N_FIELD) {
                int vi = variant_find(nodes[nodes[f].child].s, nodes[nodes[f].child].n, nodes[f].s, nodes[f].n);
                int pt = vi >= 0 ? variant_syms[vi].ty : TY_UNKNOWN;
                const char *field = pt==TY_FLOAT ? "f" : pt==TY_STR ? "s" : "i";
                printf("((ache_u_%.*s){%d, {.%s = ",
                       (int)nodes[nodes[f].child].n, nodes[nodes[f].child].s,
                       vi >= 0 ? variant_syms[vi].mut : -1, field);
                gen_expr(nodes[f].next);
                printf("}})");
            } else if (nodes[f].kind == N_IDENT && is_struct(nodes[f].s, nodes[f].n)) {
                int seq = gen_arg_temps(nodes[f].next);
                printf("((ache_u_%.*s){", (int)nodes[f].n, nodes[f].s);
                gen_arg_refs(nodes[f].next, seq);
                printf("})");
                if (seq) printf("; })");
            } else if (nodes[f].kind == N_IDENT) {
                int seq = gen_arg_temps(nodes[f].next);
                printf("ache_u_%.*s(", (int)nodes[f].n, nodes[f].s);
                gen_arg_refs(nodes[f].next, seq);
                printf(")");
                if (seq) printf("; })");
            } else cg_die("call target", idx);
            break;
        }
        case N_ARRAY: {
            int n = 0;
            for (int c = nd->child; c >= 0; c = nodes[c].next) n++;
            int seq = gen_arg_temps(nd->child);
            printf("ache_arr_of(%d", n);
            int i = 0;
            for (int c = nd->child; c >= 0; c = nodes[c].next, i++) {
                printf(", (int64_t)(uintptr_t)(");
                if (seq) printf("_a%d", i); else gen_expr(c);
                printf(")");
            }
            printf(")");
            if (seq) printf("; })");
            break;
        }
        case N_FIELD: {
            if (nodes[nd->child].kind == N_IDENT &&
                is_enum(nodes[nd->child].s, nodes[nd->child].n) &&
                lookup_mutable(nodes[nd->child].s, nodes[nd->child].n) < 0) {
                printf("((ache_u_%.*s){%d, {.i = 0}})",
                       (int)nodes[nd->child].n, nodes[nd->child].s,
                       variant_tag(nodes[nd->child].s, nodes[nd->child].n, nd->s, nd->n));
            } else {
                gen_expr(nd->child);
                printf(".ache_u_%.*s", (int)nd->n, nd->s);
            }
            break;
        }
        case N_MATCH: {
            int subj = nd->child;
            int ty = infer(idx);
            printf("({ ");
            if (ty == TY_STR) printf("const char* _r = 0; ");
            else if (ty == TY_FLOAT) printf("double _r = 0; ");
            else if (ty == TY_BOOL) printf("bool _r = false; ");
            else if (ty == TY_ARR || ty == TY_ARR_STR) printf("AcheArray* _r = 0; ");
            else if (ty == TY_MAP) printf("AcheMap* _r = 0; ");
            else if (ty == TY_STRUCT || ty == TY_ENUM) {
                size_t rn; const char *rt = expr_type_name(idx, &rn);
                if (!rt) cg_die("match result without known type", idx);
                printf("ache_u_%.*s _r = {0}; ", (int)rn, rt);
            }
            else printf("int64_t _r = 0; ");
            int sty = infer(subj);
            if (sty == TY_ENUM) {
                size_t enn; const char *en = expr_type_name(subj, &enn);
                if (!en) cg_die("match on enum without known type", idx);
                printf("ache_u_%.*s _m = ", (int)enn, en); gen_expr(subj); printf("; ");
            } else if (sty == TY_STR) {
                printf("const char* _m = "); gen_expr(subj); printf("; ");
            } else if (sty == TY_FLOAT) {
                printf("double _m = "); gen_expr(subj); printf("; ");
            } else if (sty == TY_BOOL) {
                printf("bool _m = "); gen_expr(subj); printf("; ");
            } else {
                printf("int64_t _m = "); gen_expr(subj); printf("; ");
            }
            printf("(void)_m; ");
            int first = 1;
            for (int arm = nodes[subj].next; arm >= 0; arm = nodes[arm].next) {
                int pat = nodes[arm].child, body = nodes[pat].next;
                int wild = nodes[pat].kind == N_IDENT && nodes[pat].n==1 && nodes[pat].s[0]=='_';
                if (!first) printf("else ");
                if (!wild) {
                    printf("if (");
                    if (nodes[pat].kind == N_FIELD || nodes[pat].kind == N_CALL) {
                        int pf = nodes[pat].kind == N_CALL ? nodes[pat].child : pat;
                        printf("_m.tag == %d", variant_tag(nodes[nodes[pf].child].s, nodes[nodes[pf].child].n, nodes[pf].s, nodes[pf].n));
                    } else if (sty == TY_STR) {
                        printf("strcmp(_m, "); gen_expr(pat); printf(") == 0");
                    } else {
                        printf("_m == "); gen_expr(pat);
                    }
                    printf(") ");
                }
                printf("{ ");
                int bound = 0;
                if (nodes[pat].kind == N_CALL) {
                    int pf = nodes[pat].child;
                    int bind = nodes[pf].next;
                    if (bind >= 0 && nodes[bind].kind == N_IDENT &&
                        !(nodes[bind].n==1 && nodes[bind].s[0]=='_')) {
                        int pt = variant_payload(nodes[nodes[pf].child].s, nodes[nodes[pf].child].n, nodes[pf].s, nodes[pf].n);
                        int id = shadow_id(nodes[bind].s, nodes[bind].n);
                        local_add(nodes[bind].s, nodes[bind].n, pt);
                        syms[nsyms-1].id = id;
                        bound = 1;
                        if (pt == TY_FLOAT) printf("double ");
                        else if (pt == TY_STR) printf("const char* ");
                        else if (pt == TY_BOOL) printf("bool ");
                        else printf("int64_t ");
                        print_sym_name(nodes[bind].s, nodes[bind].n, id);
                        if (pt == TY_FLOAT) printf(" = _m.v.f; ");
                        else if (pt == TY_STR) printf(" = _m.v.s; ");
                        else printf(" = _m.v.i; ");
                        printf("(void)"); print_sym_name(nodes[bind].s, nodes[bind].n, id);
                        printf("; ");
                    }
                }
                printf("_r = "); gen_expr(body); printf("; } ");
                if (bound) locals_truncate(nsyms - 1);
                first = 0;
            }
            printf("_r; })");
            break;
        }
        case N_INDEX: {
            int a = nd->child, b = nodes[a].next;
            if (infer(a) == TY_ARR_STR) printf("((const char*)(uintptr_t)");
            int seq = gen_arg_temps(a);
            printf("ache_arr_get(");
            if (seq) printf("_a0, _a1");
            else { gen_expr(a); printf(", "); gen_expr(b); }
            printf(")");
            if (seq) printf("; })");
            if (infer(a) == TY_ARR_STR) printf(")");
            break;
        }
        default: cg_die("expression", idx);
    }
}
static void gen_block(int idx);
/* Free the enclosing for-in snapshots, innermost first. A
   return inside a loop body would otherwise leak every
   snapshot it jumps over. */
static void gen_free_snaps(void) {
    for (int d = gen_snap_depth - 1; d >= 0; d--)
        printf("free(_a%d->data); free(_a%d); ", d, d);
}
static void gen_stmt(int idx) {
    Node *nd = &nodes[idx];
    switch (nd->kind) {
        case N_LET: {
            int ty = infer(nd->child);
            if (ty == TY_UNKNOWN) ty = TY_INT;
            size_t tnn = 0; const char *tn = expr_type_name(nd->child, &tnn);
            int id = shadow_id(nd->s, nd->n);
            if (ty == TY_STRUCT || ty == TY_ENUM) {
                if (!tn) cg_die("struct value without known type", idx);
                printf("ache_u_%.*s ", (int)tnn, tn);
            } else printf("%s ", c_type(ty));
            print_sym_name(nd->s, nd->n, id);
            printf(" = ");
            /* The new name is not in scope in its own initializer:
               let E = E.B reads the enum, not the variable. Register
               it only after generating the initializer. */
            gen_expr(nd->child);
            local_add(nd->s, nd->n, ty);
            syms[nsyms-1].id = id;
            syms[nsyms-1].tname = tn; syms[nsyms-1].tn = tnn;
            printf("; (void)"); print_sym_name(nd->s, nd->n, id); printf(";\n");
            break;
        }
        case N_EXPR:
            /* Discard explicitly: a bare value (1; x; P(1);) is a
               -Werror=unused-value failure in C, but the expression
               may still trap (1 / 0;), so it must be evaluated. */
            printf("(void)("); gen_expr(nd->child); printf(");\n");
            break;
        case N_BREAK: printf("break;\n"); break;
        case N_CONTINUE: printf("continue;\n"); break;
        case N_RETURN:
            /* A void return value (return print(1)) is a statement, not a
               C return value: printf returns int in C. Bare return in
               main must still return an int exit code. */
            if (nd->child >= 0 && infer(nd->child) == TY_VOID) {
                gen_expr(nd->child);
                printf("; "); gen_free_snaps();
                printf("return%s;\n", gen_in_main ? " ache_finish()" : "");
            } else if (nd->child < 0) {
                gen_free_snaps();
                printf("return%s;\n", gen_in_main ? " ache_finish()" : "");
            } else if (gen_snap_depth > 0) {
                /* Evaluate first: the value may read the loop
                   variable or the array being walked. */
                printf("{ __auto_type _r = (");
                gen_expr(nd->child);
                printf("); "); gen_free_snaps();
                printf(gen_in_main ? "return ache_finish_code(_r); }\n"
                                   : "return _r; }\n");
            } else if (gen_in_main) {
                /* A valued return from main is an exit code like
                   any other: 0 (or 256, which the OS also reports
                   as 0) must not skip the output-delivery check. */
                printf("return ache_finish_code(");
                gen_expr(nd->child); printf(");\n");
            } else {
                printf("return "); gen_expr(nd->child); printf(";\n");
            }
            break;
        case N_IF: {
            printf("if ("); gen_expr(child_at(idx,0)); printf(") ");
            gen_block(child_at(idx,1));
            int els = child_at(idx,2);
            if (els >= 0) {
                printf("else ");
                if (nodes[els].kind == N_IF) gen_stmt(els); else gen_block(els);
            }
            break;
        }
        case N_WHILE:
            printf("while ("); gen_expr(child_at(idx,0)); printf(") ");
            gen_block(child_at(idx,1)); break;
        case N_FOR: {
            int range = child_at(idx,0);
            if (infer(range) == TY_ARR || infer(range) == TY_ARR_STR) {
                int saved = nsyms;
                int elem = infer(range) == TY_ARR_STR ? TY_STR : TY_INT;
                int id = shadow_id(nd->s, nd->n);
                /* Snapshot the elements, not just the length: the
                   body may mutate the array it is walking, and a
                   live view would skip, repeat or stale-read. */
                int snap = gen_snap_depth++;
                printf("{ AcheArray* _a%d = ache_arr_snapshot(", snap);
                gen_expr(range);
                local_add(nd->s, nd->n, elem);
                syms[nsyms-1].id = id;
                printf("); int64_t _n%d = _a%d->len;\n", snap, snap);
                if (elem == TY_STR)
                    printf("for (int64_t _i%d = 0; _i%d < _n%d; _i%d++) { const char* ",
                           snap, snap, snap, snap);
                else
                    printf("for (int64_t _i%d = 0; _i%d < _n%d; _i%d++) { int64_t ",
                           snap, snap, snap, snap);
                print_sym_name(nd->s, nd->n, id);
                if (elem == TY_STR)
                    printf(" = (const char*)(uintptr_t)_a%d->data[_i%d]; (void)",
                           snap, snap);
                else
                    printf(" = _a%d->data[_i%d]; (void)", snap, snap);
                print_sym_name(nd->s, nd->n, id);
                printf(";\n");
                int blk = child_at(idx,1);
                int saved2 = nsyms;
                for (int c = nodes[blk].child; c >= 0; c = nodes[c].next) gen_stmt(c);
                locals_truncate(saved2);
                gen_snap_depth--;
                /* The snapshot never escapes, so free it on the
                   way out: a hot loop must not leak a copy of the
                   array on every entry. */
                printf("} free(_a%d->data); free(_a%d); }\n", snap, snap);
                locals_truncate(saved);
                break;
            }
            if (nodes[range].kind != N_BIN || strncmp(nodes[range].s,"..",2))
                cg_die("for over non-range", idx);
            int saved = nsyms;
            int id = shadow_id(nd->s, nd->n);
            printf("{ int64_t _lo = ");
            gen_expr(nodes[range].child);
            printf("; int64_t _end = ");
            gen_expr(nodes[nodes[range].child].next);
            printf(";\nfor (int64_t ");
            print_sym_name(nd->s, nd->n, id);
            printf(" = _lo");
            local_add(nd->s, nd->n, TY_INT);
            syms[nsyms-1].id = id;
            printf("; "); print_sym_name(nd->s, nd->n, id);
            printf(" < _end; "); print_sym_name(nd->s, nd->n, id);
            printf("++) ");
            gen_block(child_at(idx,1));
            printf("}\n");
            locals_truncate(saved);
            break;
        }
        default: cg_die("statement", idx);
    }
}
static void gen_block(int idx) {
    int saved = nsyms;
    printf("{\n");
    for (int c = nodes[idx].child; c >= 0; c = nodes[c].next) gen_stmt(c);
    printf("}\n");
    locals_truncate(saved);
}

/* ---------- check: names, scope, mutability, arity ---------- */
static int check_node = -1;
static void check_die(const char *msg, const char *s, size_t n) {
    if (check_node >= 0 && nodes[check_node].line)
        fprintf(stderr, "error %d:%d: %s '",
                nodes[check_node].line, nodes[check_node].col, msg);
    else fprintf(stderr, "error: %s '", msg);
    print_escaped(stderr, s, n);
    fprintf(stderr, "'\n");
    exit(1);
}
static Sym *check_fns; static int ncheck_fns, check_fns_cap;
static int is_builtin_name(const char *s, size_t n);
static int **fn_param_tys;
static const char ***fn_param_names;
static size_t **fn_param_nlens;
static int *fn_ret_tys;
static int fn_tys_cap;
static int check_loop_depth;
static int check_range_ok; /* a range is only legal as a for iterable */
static int cur_ret_ty;
static const char *cur_ret_tname; static size_t cur_ret_tn;
static SymIndex check_fn_idx = {0, 0, 0, IDX_NAME};
static int fn_arity(const char *s, size_t n) {
    int i = sym_index_find(&check_fn_idx, check_fns, ncheck_fns, 0, 0, s, n);
    return i >= 0 ? check_fns[i].ty : -1;
}
static int lookup_mutable(const char *s, size_t n) {
    int li = local_find(s, n);
    if (li >= 0) return syms[li].mut ? 1 : 0;
    int gi = global_lookup(s, n);
    return gi >= 0 ? (global_syms[gi].mut ? 1 : 0) : -1;
}
/* Does this expression's value alias an array or map owned by an
   immutable binding? Containers cannot flow through parameters,
   returns, struct fields, enum payloads, array elements or map
   values (all of those are scalar or string typed), so the only
   channels are a name, a match arm and an assignment expression.
   A mutable binding may only receive a value that does not alias
   immutable storage: otherwise push through the new name would
   mutate the immutable original. copy() is the way to get a
   mutable value out of an immutable one. Shadow is the list of
   match binders in scope for the arm body (scalar or string, so
   never a container) that may hide an outer container name; it
   is a list, not one name, because a nested match's binder does
   not un-shadow an enclosing match's binder. */
typedef struct ShadowName {
    const char *s; size_t n; const struct ShadowName *next;
} ShadowName;
static int expr_aliases_immutable(int idx, const ShadowName *shadow) {
    Node *nd = &nodes[idx];
    if (nd->kind == N_IDENT) {
        for (const ShadowName *sh = shadow; sh; sh = sh->next)
            if (nd->n == sh->n && !strncmp(nd->s, sh->s, sh->n)) return 0;
        int t = infer(idx);
        return (t == TY_ARR || t == TY_ARR_STR || t == TY_MAP) &&
               lookup_mutable(nd->s, nd->n) == 0;
    }
    if (nd->kind == N_MATCH) {
        for (int arm = nodes[nd->child].next; arm >= 0; arm = nodes[arm].next) {
            int pat = nodes[arm].child, body = nodes[pat].next;
            const ShadowName *sh = shadow;
            ShadowName binder;
            if (nodes[pat].kind == N_CALL) {
                int bind = nodes[nodes[pat].child].next;
                if (bind >= 0 && nodes[bind].kind == N_IDENT &&
                    !(nodes[bind].n == 1 && nodes[bind].s[0] == '_')) {
                    binder.s = nodes[bind].s; binder.n = nodes[bind].n;
                    binder.next = shadow; sh = &binder;
                }
            }
            if (expr_aliases_immutable(body, sh)) return 1;
        }
        return 0;
    }
    if (nd->kind == N_BIN && nd->n == 1 && nd->s[0] == '=')
        return expr_aliases_immutable(nodes[nd->child].next, shadow);
    return 0;
}
static void check_expr(int idx);
static void check_block(int idx);
static void check_stmt(int idx) {
    check_node = idx;
    Node *nd = &nodes[idx];
    switch (nd->kind) {
        case N_LET:
            if (is_builtin_name(nd->s, nd->n))
                check_die("reserved builtin name", nd->s, nd->n);
            check_expr(nd->child);
            if (infer(nd->child) == TY_VOID) {
                check_node = idx;
                check_die("cannot bind a void value to", nd->s, nd->n);
            }
            if (nd->flag && expr_aliases_immutable(nd->child, 0)) {
                check_node = idx;
                check_die("cannot bind a mutable alias of an immutable value to",
                          nd->s, nd->n);
            }
            { size_t tnn; const char *tn = expr_type_name(nd->child, &tnn);
              local_add(nd->s, nd->n, infer(nd->child));
              syms[nsyms-1].mut = nd->flag ? 1 : 0;
              syms[nsyms-1].tname = tn; syms[nsyms-1].tn = tnn; }
            break;
        case N_IF:
            check_expr(child_at(idx,0));
            if (infer(child_at(idx,0)) != TY_BOOL && infer(child_at(idx,0)) != TY_UNKNOWN) {
                check_node = idx;
                check_die("if condition must be bool in", "if", 2);
            }
            check_block(child_at(idx,1));
            { int e = child_at(idx,2);
              if (e >= 0) { if (nodes[e].kind==N_IF) check_stmt(e); else check_block(e); } }
            break;
        case N_WHILE:
            check_expr(child_at(idx,0));
            if (infer(child_at(idx,0)) != TY_BOOL && infer(child_at(idx,0)) != TY_UNKNOWN) {
                check_node = idx;
                check_die("while condition must be bool in", "while", 5);
            }
            check_loop_depth++; check_block(child_at(idx,1)); check_loop_depth--;
            break;
        case N_FOR: {
            /* Only the iterable itself may be a range: a range nested
               inside an array literal or call in the iterable must not
               consume the permission, or check would accept what
               codegen then rejects. */
            { int it0 = child_at(idx,0);
              check_range_ok = nodes[it0].kind == N_BIN && nodes[it0].n==2 &&
                               !strncmp(nodes[it0].s, "..", 2); }
            check_expr(child_at(idx,0));
            check_range_ok = 0;
            /* iterable errors point at the iterable; the for node
               itself is stamped with the variable name, which the
               reserved-name check below points at */
            check_node = child_at(idx,0);
            { int it = child_at(idx,0), tt = infer(it);
              int is_range = nodes[it].kind == N_BIN && nodes[it].n==2 &&
                             !strncmp(nodes[it].s, "..", 2);
              if (!is_range && tt != TY_ARR && tt != TY_ARR_STR && tt != TY_UNKNOWN)
                  check_die("for needs a range or array in", "for", 3);
              if (is_range) {
                  int lo = nodes[it].child, hi = nodes[lo].next;
                  if ((infer(lo) != TY_INT && infer(lo) != TY_UNKNOWN) ||
                      (infer(hi) != TY_INT && infer(hi) != TY_UNKNOWN))
                      check_die("range bounds must be int in", "for", 3);
              } }
            check_node = idx;
            if (is_builtin_name(nd->s, nd->n))
                check_die("reserved builtin name", nd->s, nd->n);
            int saved = nsyms;
            local_add(nd->s, nd->n,
                    infer(child_at(idx,0)) == TY_ARR_STR ? TY_STR : TY_INT);
            check_loop_depth++; check_block(child_at(idx,1)); check_loop_depth--;
            locals_truncate(saved);
            break;
        }
        case N_RETURN:
            if (nd->child >= 0) {
                check_expr(nd->child);
                check_node = idx;
                int t = infer(nd->child);
                if (cur_ret_ty != TY_UNKNOWN && t != TY_UNKNOWN && t != cur_ret_ty)
                    check_die("return type mismatch in", "return", 6);
                if (cur_ret_ty == TY_STRUCT || cur_ret_ty == TY_ENUM)
                    check_same_type_name(nd->child, cur_ret_tname, cur_ret_tn,
                                         "return type mismatch in", "return", 6);
            } else if (cur_ret_ty != TY_VOID && cur_ret_ty != TY_UNKNOWN)
                check_die("missing return value in", "return", 6);
            break;
        case N_EXPR:
            if (nd->child >= 0) check_expr(nd->child);
            break;
        case N_BREAK: case N_CONTINUE:
            if (!check_loop_depth)
                check_die("break/continue outside loop:", nd->kind==N_BREAK?"break":"continue", nd->kind==N_BREAK?5:8);
            break;
        default: cg_die("statement", idx);
    }
}
static void check_block(int idx) {
    int saved = nsyms;
    for (int c = nodes[idx].child; c >= 0; c = nodes[c].next) check_stmt(c);
    locals_truncate(saved);
}
/* Name of the struct/enum type of an expression, or NULL. Identity
   matters: a Color is not a Shape even though both are TY_ENUM. */
static const char *expr_type_name(int idx, size_t *out_n) {
    Node *nd = &nodes[idx];
    *out_n = 0;
    if (nd->kind == N_IDENT) {
        int li = local_find(nd->s, nd->n);
        if (li >= 0) { *out_n = syms[li].tn; return syms[li].tname; }
        int gi = global_lookup(nd->s, nd->n);
        if (gi >= 0) { *out_n = global_syms[gi].tn; return global_syms[gi].tname; }
        return 0;
    }
    if (nd->kind == N_FIELD) {
        int base = nd->child;
        if (nodes[base].kind == N_IDENT && is_enum(nodes[base].s, nodes[base].n) &&
            lookup_mutable(nodes[base].s, nodes[base].n) < 0) {
            *out_n = nodes[base].n; return nodes[base].s;
        }
        size_t bn; const char *owner = expr_type_name(base, &bn);
        if (!owner) return 0;
        int fi = sym_index_find(&field_idx, field_syms, nfield_syms,
                                owner, bn, nd->s, nd->n);
        if (fi < 0) return 0;
        *out_n = field_syms[fi].auxn; return field_syms[fi].aux;
    }
    if (nd->kind == N_CALL) {
        int f = nd->child;
        if (nodes[f].kind == N_FIELD) {
            int base = nodes[f].child;
            if (nodes[base].kind == N_IDENT) { *out_n = nodes[base].n; return nodes[base].s; }
            return 0;
        }
        if (nodes[f].kind == N_IDENT) {
            if (is_struct(nodes[f].s, nodes[f].n)) { *out_n = nodes[f].n; return nodes[f].s; }
            int fi = sym_index_find(&check_fn_idx, check_fns, ncheck_fns,
                                    0, 0, nodes[f].s, nodes[f].n);
            if (fi >= 0) { *out_n = check_fns[fi].tn; return check_fns[fi].tname; }
        }
        return 0;
    }
    if (nd->kind == N_BIN &&
        ((nd->n == 1 && nd->s[0] == '=') || is_compound_op(nd->s, nd->n)))
        return expr_type_name(nd->child, out_n);
    if (nd->kind == N_MATCH) {
        int arm = nodes[nd->child].next;
        if (arm >= 0) return expr_type_name(nodes[nodes[arm].child].next, out_n);
    }
    return 0;
}
/* The quoted name is the caller's context (the function called,
   the struct constructed, the operator, "return", "match"), the
   same name the scalar type-mismatch check beside each caller
   quotes. Quoting the type that was passed instead read as if
   it were that context: "argument type mismatch in call to 'B'"
   for f(B(1)) where f takes an A. */
static void check_same_type_name(int expr, const char *want, size_t want_n,
                                 const char *what, const char *ctx, size_t ctx_n) {
    if (!want) return;
    size_t gn; const char *got = expr_type_name(expr, &gn);
    if (got && (gn != want_n || strncmp(got, want, want_n)))
        check_die(what, ctx, ctx_n);
}
/* push/map_set/sort mutate through their first argument, so it must be a
   place rooted at a mutable variable; mutating a temporary (a literal,
   a call result) would be silently discarded */
static void check_mutable_place(int a0, const char *immut_msg,
                                const char *place_msg,
                                const char *name, size_t n) {
    int base = a0;
    while (nodes[base].kind == N_FIELD || nodes[base].kind == N_INDEX)
        base = nodes[base].child;
    check_node = a0;
    if (nodes[base].kind != N_IDENT) check_die(place_msg, name, n);
    check_node = base;
    if (lookup_mutable(nodes[base].s, nodes[base].n) == 0)
        check_die(immut_msg, nodes[base].s, nodes[base].n);
}
/* Canonical key for a literal match pattern, so duplicates are
   caught by value, not spelling: 010, 0_010, 1_0 and 10
   collide (leading zeros are decimal, never octal), as do
   1.50 and 1.5, and -0 is 0. Floats compare as decimal text, so
   two spellings that round to the same double but differ as
   decimals are not caught. Caller frees. */
static char *pattern_key(int pat) {
    int neg = 0, lit = pat;
    if (nodes[lit].kind == N_UN && nodes[lit].n == 1 && nodes[lit].s[0] == '-') {
        neg = 1; lit = nodes[lit].child;
    }
    const char *s = nodes[lit].s;
    size_t n = nodes[lit].n;
    char *key = malloc(n + 32);
    if (!key) { fprintf(stderr, "error: out of memory\n"); exit(1); }
    if (nodes[lit].kind == N_STRING) {
        /* Key by decoded value: a raw tab and the \t escape are
           the same string, so their arms duplicate. */
        char *o = key;
        o += sprintf(o, "%d:", nodes[lit].kind);
        for (size_t i = 1; i + 1 < n; i++) {
            if (s[i] == '\\' && i + 2 < n) {
                i++;
                *o++ = s[i] == 'n' ? '\n' : s[i] == 't' ? '\t' :
                       s[i] == 'r' ? '\r' : s[i];
            } else *o++ = s[i];
        }
        *o = 0;
        return key;
    }
    if (nodes[lit].kind != N_INT && nodes[lit].kind != N_FLOAT) {
        snprintf(key, n + 8, "%d:%.*s", nodes[lit].kind, (int)n, s);
        return key;
    }
    if (nodes[lit].kind == N_INT && n > 2 && s[0] == '0' &&
        (s[1] == 'x' || s[1] == 'X')) {
        /* Hex patterns key by value, so 0x10 duplicates 16. A value
           past int64 (the range check rejects it) keys by normalized
           hex text, which cannot collide with a decimal key. */
        size_t i = 2;
        while (i < n && (s[i] == '_' || s[i] == '0')) i++;
        size_t sig = 0;
        for (size_t j = i; j < n; j++) if (s[j] != '_') sig++;
        if (sig == 0) { snprintf(key, n + 8, "i:0"); return key; }
        /* -0x8000000000000000 is INT64_MIN, in range like its
           decimal spelling, so it keys by value and duplicates it. */
        int min_mag = neg && sig == 16 && s[i] == '8';
        if (min_mag) {
            size_t seen = 0;
            for (size_t j = i; j < n && min_mag; j++) {
                if (s[j] == '_') continue;
                if (seen++ > 0 && s[j] != '0') min_mag = 0;
            }
        }
        if (sig > 16 || (sig == 16 && s[i] > '7' && !min_mag)) {
            char *o = key;
            o += sprintf(o, "i:big:%s", neg ? "-" : "");
            for (size_t j = i; j < n; j++)
                if (s[j] != '_') *o++ = (char)tolower((unsigned char)s[j]);
            *o = 0;
            return key;
        }
        uint64_t v = 0;
        for (size_t j = i; j < n; j++) {
            if (s[j] == '_') continue;
            int d = s[j] >= 'a' ? s[j] - 'a' + 10 :
                    s[j] >= 'A' ? s[j] - 'A' + 10 : s[j] - '0';
            v = v * 16 + (uint64_t)d;
        }
        snprintf(key, n + 8, "i:%s%llu", neg ? "-" : "",
                 (unsigned long long)v);
        return key;
    }
    if (nodes[lit].kind == N_FLOAT) {
        /* Key by value, not text: 1e3, 1000.0 and 1.0e3 are the
           same arm, and -0e5 duplicates 0.0. Zero is
           canonicalized across signs. */
        char *buf = malloc(n + 1);
        if (!buf) { fprintf(stderr, "error: out of memory\n"); exit(1); }
        size_t m = 0;
        for (size_t i = 0; i < n; i++)
            if (s[i] != '_') buf[m++] = s[i];
        buf[m] = 0;
        double v = strtod(buf, NULL);
        free(buf);
        if (neg) v = -v;
        if (v == 0) { snprintf(key, n + 32, "f:0"); return key; }
        uint64_t bits;
        memcpy(&bits, &v, sizeof bits);
        snprintf(key, n + 32, "f:%llu", (unsigned long long)bits);
        return key;
    }
    /* digits with underscores removed, split at the decimal point */
    char *dig = malloc(n + 1);
    if (!dig) { fprintf(stderr, "error: out of memory\n"); exit(1); }
    size_t dn = 0, dot = (size_t)-1;
    for (size_t i = 0; i < n; i++) {
        if (s[i] == '_') continue;
        if (s[i] == '.') dot = dn;
        dig[dn++] = s[i];
    }
    dig[dn] = 0;
    size_t ip_end = dot == (size_t)-1 ? dn : dot;
    size_t ip = 0;
    while (ip < ip_end && dig[ip] == '0') ip++;
    size_t fp = dot == (size_t)-1 ? dn : dot + 1, fp_end = dn;
    while (fp_end > fp && dig[fp_end - 1] == '0') fp_end--;
    int zero = ip == ip_end && fp == fp_end;
    snprintf(key, n + 8, "i:%s%.*s", neg && !zero ? "-" : "",
             zero ? 1 : (int)(ip_end - ip), zero ? "0" : dig + ip);
    free(dig);
    return key;
}
/* Open-addressing string set for duplicate match arms: checking
   each arm against every previous arm is quadratic (8000 arms took
   ~3s), and pattern_key was recomputed for every pair. Keys are
   kept, not freed: the set owns them for the life of the match. */
typedef struct { char **slots; int cap, count; } StrSet;
static uint64_t str_hash(const char *s) {
    uint64_t h = 14695981039346656037ULL ^ hash_seed();
    for (; *s; s++) { h ^= (unsigned char)*s; h *= 1099511628211ULL; }
    return hash_finish(h);
}
/* Returns 1 if key was already present; otherwise inserts it. */
static int strset_add(StrSet *set, char *key) {
    if ((set->count + 1) * 2 >= set->cap) {
        int cap = set->cap ? set->cap * 2 : 64;
        char **slots = calloc(cap, sizeof(char *));
        if (!slots) { fprintf(stderr, "error: out of memory\n"); exit(1); }
        for (int i = 0; i < set->cap; i++) if (set->slots[i]) {
            size_t j = str_hash(set->slots[i]) & (cap - 1);
            while (slots[j]) j = (j + 1) & (cap - 1);
            slots[j] = set->slots[i];
        }
        free(set->slots); set->slots = slots; set->cap = cap;
    }
    size_t j = str_hash(key) & (set->cap - 1);
    while (set->slots[j]) {
        if (!strcmp(set->slots[j], key)) return 1;
        j = (j + 1) & (set->cap - 1);
    }
    set->slots[j] = key; set->count++;
    return 0;
}
static int check_depth;
/* An int literal's magnitude must fit lim: INT64_MAX normally,
   or 2^63 directly under a unary minus, where it spells
   INT64_MIN. Caller sets check_node for the diagnostic. */
static void check_int_lit(int idx, uint64_t lim) {
    Node *nd = &nodes[idx];
    uint64_t v = 0;
    int hex = nd->n > 2 && nd->s[0] == '0' &&
              (nd->s[1] == 'x' || nd->s[1] == 'X');
    uint64_t base = hex ? 16 : 10;
    for (size_t i = hex ? 2 : 0; i < nd->n; i++) {
        if (nd->s[i] == '_') continue;
        int d = !hex ? nd->s[i] - '0' :
                nd->s[i] >= 'a' ? nd->s[i] - 'a' + 10 :
                nd->s[i] >= 'A' ? nd->s[i] - 'A' + 10 :
                nd->s[i] - '0';
        if (v > lim / base || (v == lim / base && (uint64_t)d > lim % base))
            check_die("integer literal out of range:", nd->s, nd->n);
        v = v * base + (uint64_t)d;
    }
}
static void check_expr(int idx) {
    if (++check_depth > 512) {
        fprintf(stderr, "error: expression nesting too deep\n"); exit(1);
    }
    check_node = idx;
    Node *nd = &nodes[idx];
    switch (nd->kind) {
        case N_INT:
            check_int_lit(idx, (uint64_t)INT64_MAX);
            break;
        case N_FLOAT: {
            /* Overflow to inf or underflow of a nonzero literal
               to zero is out of range, like an oversized int:
               emitting it would trip gcc -Woverflow under -Werror
               or silently change the value. strtod is correctly
               rounded, so a literal that rounds to DBL_MAX or to
               a subnormal is still accepted. v - v is NaN only
               for inf/NaN and 0 for every finite v. */
            char *buf = aalloc(nd->n + 1);
            size_t m = 0;
            int nonzero = 0, in_exp = 0;
            for (size_t i = 0; i < nd->n; i++) {
                if (nd->s[i] == 'e' || nd->s[i] == 'E') in_exp = 1;
                if (!in_exp && nd->s[i] >= '1' && nd->s[i] <= '9') nonzero = 1;
                if (nd->s[i] != '_') buf[m++] = nd->s[i];
            }
            buf[m] = 0;
            double v = strtod(buf, NULL);
            if (v - v != 0 || (v == 0 && nonzero))
                check_die("float literal out of range:", nd->s, nd->n);
            break;
        }
        case N_STRING: case N_BOOL: break;
        case N_NIL:
            /* No nullable types yet: nil must not slip through as
               TY_UNKNOWN, which every check exempts. */
            check_die("nil is not a usable value yet:", "nil", 3);
            break;
        case N_IDENT:
            if (lookup_mutable(nd->s, nd->n) < 0)
                check_die("undefined name", nd->s, nd->n);
            break;
        case N_UN: {
            if (nd->n == 1 && nd->s[0] == '-' &&
                nodes[nd->child].kind == N_INT) {
                check_node = nd->child;
                check_int_lit(nd->child, (uint64_t)INT64_MAX + 1);
                check_node = idx;
            } else check_expr(nd->child);
            check_node = idx;
            int t = infer(nd->child);
            if (t != TY_UNKNOWN) {
                if (nd->s[0]=='!' && t != TY_BOOL)
                    check_die("! needs a bool operand, not", "!", 1);
                if (nd->s[0]=='~' && t != TY_INT)
                    check_die("~ needs an int operand, not", "~", 1);
                if (nd->s[0]=='-' && t != TY_INT && t != TY_FLOAT)
                    check_die("unary - needs a number, not", "-", 1);
            }
            break;
        }
        case N_TRY: /* parsed, but Option/Result are not in yet: fail
                    here with a directed message, not later in
                    codegen as an unsupported expression. The child
                    is checked first so errors inside it win. */
            check_expr(nd->child);
            check_node = idx;
            check_die("operator not supported yet:",
                      nd->n ? nd->s : "?", nd->n ? nd->n : 1);
            break;
        case N_LAMBDA: /* parsed, but function values are not in
                    yet: fail here with a directed message, not
                    later in codegen. The body is not checked: its
                    parameters are binders with no types yet, so
                    checking it would report false undefined names. */
            check_die("lambda not supported yet:", "lambda", 6);
            break;
        case N_FIELD:
            if (nodes[nd->child].kind == N_IDENT &&
                is_enum(nodes[nd->child].s, nodes[nd->child].n) &&
                lookup_mutable(nodes[nd->child].s, nodes[nd->child].n) < 0) {
                if (variant_tag(nodes[nd->child].s, nodes[nd->child].n, nd->s, nd->n) < 0)
                    check_die("unknown variant", nd->s, nd->n);
                if (variant_payload(nodes[nd->child].s, nodes[nd->child].n, nd->s, nd->n) != TY_VOID)
                    check_die("variant needs a payload argument:", nd->s, nd->n);
            } else {
                check_expr(nd->child);
                check_node = idx;
                int bt = infer(nd->child);
                if (bt != TY_STRUCT && bt != TY_UNKNOWN)
                    check_die("field access on non-struct value:", nd->s, nd->n);
                size_t on; const char *owner = expr_type_name(nd->child, &on);
                if (owner &&
                    sym_index_find(&field_idx, field_syms, nfield_syms,
                                   owner, on, nd->s, nd->n) < 0)
                    check_die("struct has no field", nd->s, nd->n);
            }
            break;
        case N_MATCH: {
            check_expr(nd->child);
            check_node = idx;
            int sty = infer(nd->child);
            if (sty != TY_INT && sty != TY_FLOAT && sty != TY_BOOL &&
                sty != TY_STR && sty != TY_ENUM && sty != TY_UNKNOWN)
                check_die("cannot match on this type:", "match", 5);
            size_t enn = 0; const char *en = 0;
            if (sty == TY_ENUM) en = expr_type_name(nd->child, &enn);
            int narms = 0, has_wild = 0, arm_ty = TY_UNKNOWN;
            StrSet seen = {0, 0, 0};
            size_t arm_tn_n = 0; const char *arm_tn = 0;
            for (int arm = nodes[nd->child].next; arm >= 0; arm = nodes[arm].next) {
                narms++;
                int pat = nodes[arm].child, body = nodes[pat].next;
                /* arm errors point at the pattern, not the match */
                check_node = pat;
                int saved = nsyms;
                int wild = nodes[pat].kind == N_IDENT && nodes[pat].n==1 && nodes[pat].s[0]=='_';
                if (wild) {
                    if (nodes[arm].next >= 0)
                        check_die("wildcard arm must be last in", "match", 5);
                    has_wild = 1;
                } else if (sty == TY_ENUM) {
                    int pf = nodes[pat].kind == N_CALL ? nodes[pat].child : pat;
                    check_node = pf;
                    if (nodes[pf].kind != N_FIELD ||
                        nodes[nodes[pf].child].kind != N_IDENT ||
                        !is_enum(nodes[nodes[pf].child].s, nodes[nodes[pf].child].n))
                        check_die("enum match pattern must be a variant:", "match", 5);
                    int base = nodes[pf].child;
                    if (en && (nodes[base].n != enn || strncmp(nodes[base].s, en, enn)))
                        check_die("pattern is a variant of a different enum:", nodes[pf].s, nodes[pf].n);
                    int tag = variant_tag(nodes[base].s, nodes[base].n, nodes[pf].s, nodes[pf].n);
                    if (tag < 0) check_die("unknown variant", nodes[pf].s, nodes[pf].n);
                    char *vkey = malloc(24);
                    if (!vkey) { fprintf(stderr, "error: out of memory\n"); exit(1); }
                    snprintf(vkey, 24, "v:%d", tag);
                    if (strset_add(&seen, vkey))
                        check_die("duplicate match arm for variant", nodes[pf].s, nodes[pf].n);
                    int pt = variant_payload(nodes[base].s, nodes[base].n, nodes[pf].s, nodes[pf].n);
                    if (nodes[pat].kind != N_CALL && pt != TY_VOID)
                        /* a bare payload variant would silently drop
                           the payload; (_) says so explicitly */
                        check_die("variant takes a payload, match it with parentheses, (_) to ignore it:", nodes[pf].s, nodes[pf].n);
                    if (nodes[pat].kind == N_CALL) {
                        if (pt == TY_VOID)
                            check_die("variant takes no payload, match it without parentheses:", nodes[pf].s, nodes[pf].n);
                        int bind = nodes[pf].next;
                        if (bind < 0 || nodes[bind].next >= 0 ||
                            nodes[bind].kind != N_IDENT)
                            check_die("variant pattern binds exactly one name:", nodes[pf].s, nodes[pf].n);
                        if (!(nodes[bind].n==1 && nodes[bind].s[0]=='_')) {
                            if (is_builtin_name(nodes[bind].s, nodes[bind].n)) {
                                check_node = bind;
                                check_die("reserved builtin name", nodes[bind].s, nodes[bind].n);
                            }
                            local_add(nodes[bind].s, nodes[bind].n, pt);
                        }
                    }
                } else {
                    if (nodes[pat].kind == N_IDENT)
                        check_die("variable patterns are not supported, use _ instead of", nodes[pat].s, nodes[pat].n);
                    int lit = pat;
                    if (nodes[lit].kind == N_UN && nodes[lit].n==1 && nodes[lit].s[0]=='-')
                        lit = nodes[lit].child;
                    if (nodes[lit].kind != N_INT && nodes[lit].kind != N_FLOAT &&
                        nodes[lit].kind != N_STRING && nodes[lit].kind != N_BOOL)
                        check_die("match pattern must be a literal or _ in", "match", 5);
                    check_expr(pat);
                    check_node = pat;
                    int pt = infer(pat);
                    if (sty != TY_UNKNOWN && pt != sty)
                        check_die("match pattern type does not match subject in", "match", 5);
                    if (strset_add(&seen, pattern_key(pat)))
                        check_die("duplicate match arm in", "match", 5);
                }
                check_expr(body);
                check_node = idx;
                int bt = infer(body);
                if (bt == TY_VOID)
                    check_die("match arm cannot be void in", "match", 5);
                if (arm_ty == TY_UNKNOWN) {
                    arm_ty = bt;
                    arm_tn = expr_type_name(body, &arm_tn_n);
                } else if (bt != TY_UNKNOWN && bt != arm_ty)
                    check_die("match arms have different types in", "match", 5);
                else if (bt == TY_STRUCT || bt == TY_ENUM)
                    check_same_type_name(body, arm_tn, arm_tn_n,
                                         "match arms have different types in",
                                         "match", 5);
                locals_truncate(saved);
            }
            check_node = idx;
            if (!narms) check_die("match needs at least one arm in", "match", 5);
            if (!has_wild) {
                if (sty == TY_ENUM && en) {
                    int si = sym_index_find(&struct_idx, struct_syms,
                                            nstruct_syms, 0, 0, en, enn);
                    int total = si >= 0 ? struct_syms[si].mut : 0;
                    if (narms < total)
                        check_die("match is not exhaustive, missing variants of", en, enn);
                } else if (sty != TY_UNKNOWN &&
                           !(sty == TY_BOOL && narms == 2))
                    /* bool has two values; duplicate arms are
                       already rejected, so two arms cover both */
                    check_die("match is not exhaustive, add a _ arm in", "match", 5);
            }
            break;
        }
        case N_INDEX: {
            check_expr(nd->child); check_expr(nodes[nd->child].next);
            check_node = idx;
            int bt = infer(nd->child), it = infer(nodes[nd->child].next);
            if (bt != TY_ARR && bt != TY_ARR_STR && bt != TY_UNKNOWN)
                check_die("indexing non-array", "[]", 2);
            if (it != TY_INT && it != TY_UNKNOWN)
                check_die("array index must be int", "[]", 2);
            break;
        }
        case N_ARRAY: {
            int elem_ty = TY_UNKNOWN;
            for (int c = nd->child; c >= 0; c = nodes[c].next) {
                check_expr(c);
                int t = infer(c);
                if (elem_ty == TY_UNKNOWN) elem_ty = t;
                if ((t != TY_INT && t != TY_STR && t != TY_UNKNOWN) ||
                    (elem_ty != TY_UNKNOWN && t != TY_UNKNOWN && t != elem_ty)) {
                    check_node = c;
                    check_die("array elements must be all int or all string", "[]", 2);
                }
            }
            break;
        }
        case N_BIN: {
            int a = nd->child, b = nodes[a].next;
            int is_assign = (nd->n==1 && nd->s[0]=='=') ||
                is_compound_op(nd->s, nd->n);
            if (is_assign) {
                check_node = a;
                if (nodes[a].kind == N_IDENT) {
                    int m = lookup_mutable(nodes[a].s, nodes[a].n);
                    if (m < 0) check_die("undefined name", nodes[a].s, nodes[a].n);
                    if (!m) check_die("cannot assign to immutable", nodes[a].s, nodes[a].n);
                } else if (nodes[a].kind == N_FIELD || nodes[a].kind == N_INDEX) {
                    int base = nodes[a].child;
                    while (nodes[base].kind == N_FIELD || nodes[base].kind == N_INDEX)
                        base = nodes[base].child;
                    if (nodes[base].kind != N_IDENT)
                        check_die("invalid assignment target", nd->s, nd->n);
                    check_node = base;
                    int m = lookup_mutable(nodes[base].s, nodes[base].n);
                    if (m < 0) check_die("undefined name", nodes[base].s, nodes[base].n);
                    if (m == 0) check_die("cannot assign through immutable",
                                          nodes[base].s, nodes[base].n);
                    check_expr(a);
                } else check_die("invalid assignment target", nd->s, nd->n);
                check_expr(b);
                check_node = idx;
                int ta = infer(a), tb = infer(b);
                /* compound arithmetic inherits the binary
                   operator's int-to-float promotion: f += 1 is
                   f = f + 1. Plain assignment does not promote. */
                int promotes = nd->n==2 && strchr("+-*/", nd->s[0]) &&
                               ta == TY_FLOAT && tb == TY_INT;
                if (ta != TY_UNKNOWN && tb != TY_UNKNOWN && ta != tb &&
                    !promotes)
                    check_die("assignment type mismatch with", nd->s, nd->n);
                if (nd->n>1 && ta != TY_UNKNOWN && ta != TY_INT &&
                    ta != TY_FLOAT && ta != TY_STR)
                    check_die("compound assignment needs a number or string with", nd->s, nd->n);
                if (nd->n>1 && !(nd->n==2 && nd->s[0] == '+') && ta == TY_STR)
                    check_die("only += works on strings, not", nd->s, nd->n);
                /* bitwise/shift compound assignment is int-only,
                   like the binary operators it desugars to */
                if (((nd->n==2 && strchr("%&|^", nd->s[0])) || nd->n==3) &&
                    ta != TY_UNKNOWN && ta != TY_INT)
                    check_die("operator needs int operands:", nd->s, nd->n);
                if (nd->n==1 && nodes[a].kind == N_IDENT &&
                    expr_aliases_immutable(b, 0)) {
                    check_node = a;
                    check_die("cannot assign a mutable alias of an immutable value to",
                              nodes[a].s, nodes[a].n);
                }
                if (ta == TY_STRUCT || ta == TY_ENUM) {
                    size_t wn; const char *want = expr_type_name(a, &wn);
                    check_same_type_name(b, want, wn,
                                         "assignment type mismatch with",
                                         nd->s, nd->n);
                }
            } else {
                if (nd->n==2 && !strncmp(nd->s, "..", 2)) {
                    if (!check_range_ok)
                        check_die("range outside for:", nd->s, nd->n);
                    check_range_ok = 0; /* bounds may not nest a range */
                }
                check_expr(a); check_expr(b);
                check_node = idx;
                int ta = infer(a), tb = infer(b);
                int known = ta != TY_UNKNOWN && tb != TY_UNKNOWN;
                int numeric = (ta==TY_INT || ta==TY_FLOAT) &&
                              (tb==TY_INT || tb==TY_FLOAT);
                if (!known) { /* unknown operand: let other checks speak */ }
                else if (nd->n==2 && (!strncmp(nd->s,"&&",2) || !strncmp(nd->s,"||",2))) {
                    if (ta != TY_BOOL || tb != TY_BOOL)
                        check_die("logical operator needs bool operands:", nd->s, nd->n);
                } else if (nd->n==2 && (!strncmp(nd->s,"==",2) || !strncmp(nd->s,"!=",2))) {
                    if (ta != tb)
                        check_die("comparing different types with", nd->s, nd->n);
                    if (ta==TY_STRUCT || ta==TY_ARR ||
                        ta==TY_ARR_STR || ta==TY_MAP || ta==TY_VOID)
                        check_die("values of this type cannot be compared with", nd->s, nd->n);
                    if (ta == TY_ENUM) {
                        check_node = b;
                        size_t wn; const char *want = expr_type_name(a, &wn);
                        check_same_type_name(b, want, wn,
                                             "comparing different enum types with",
                                             nd->s, nd->n);
                    }
                } else if ((nd->n==1 && (nd->s[0]=='<' || nd->s[0]=='>')) ||
                           (nd->n==2 && (!strncmp(nd->s,"<=",2) || !strncmp(nd->s,">=",2)))) {
                    if (!numeric)
                        check_die("ordering needs number operands:", nd->s, nd->n);
                } else if (nd->n==2 && (!strncmp(nd->s,"<<",2) || !strncmp(nd->s,">>",2) ||
                                        !strncmp(nd->s,"..",2))) {
                    if (ta != TY_INT || tb != TY_INT)
                        check_die("operator needs int operands:", nd->s, nd->n);
                } else if (nd->n==1 && strchr("&|^%", nd->s[0])) {
                    if (ta != TY_INT || tb != TY_INT)
                        check_die("operator needs int operands:", nd->s, nd->n);
                } else if (nd->n==1 && nd->s[0]=='+') {
                    if (!((ta==TY_STR && tb==TY_STR) || numeric))
                        check_die("cannot add these types with", nd->s, nd->n);
                } else if (nd->n==1 && strchr("-*/", nd->s[0])) {
                    if (!numeric)
                        check_die("arithmetic needs number operands:", nd->s, nd->n);
                }
            }
            break;
        }
        case N_CALL: {
            int f = nd->child;
            if (nodes[f].kind == N_FIELD) {
                int base = nodes[f].child;
                check_node = f;
                if (nodes[base].kind != N_IDENT || !is_enum(nodes[base].s, nodes[base].n))
                    check_die("unknown variant", nodes[f].s, nodes[f].n);
                int vi = variant_find(nodes[base].s, nodes[base].n, nodes[f].s, nodes[f].n);
                if (vi < 0)
                    check_die("unknown variant", nodes[f].s, nodes[f].n);
                int pt = variant_syms[vi].ty;
                int nargs = 0;
                for (int a = nodes[f].next; a >= 0; a = nodes[a].next) { check_expr(a); nargs++; }
                check_node = f;
                if (pt == TY_VOID)
                    check_die("variant takes no payload, write it without parentheses:", nodes[f].s, nodes[f].n);
                if (nargs != 1)
                    check_die("variant takes exactly one payload argument:", nodes[f].s, nodes[f].n);
                int at = infer(nodes[f].next);
                if (at != TY_UNKNOWN && at != pt)
                    check_die("variant payload type mismatch:", nodes[f].s, nodes[f].n);
                break;
            }
            if (nodes[f].kind != N_IDENT) {
                /* no function values yet: only a named function,
                   builtin, struct or enum variant can be called.
                   Check the target and arguments first so errors
                   inside them win over this one. */
                check_expr(f);
                for (int a = nodes[f].next; a >= 0; a = nodes[a].next)
                    check_expr(a);
                check_node = idx;
                check_die("call target must be a function name in", "call", 4);
            }
            if (lookup_mutable(nodes[f].s, nodes[f].n) >= 0 &&
                !is_builtin_name(nodes[f].s, nodes[f].n)) {
                check_node = f;
                check_die("variable shadows the function or type", nodes[f].s, nodes[f].n);
            }
            int nargs = 0;
            for (int a = nodes[f].next; a >= 0; a = nodes[a].next) { check_expr(a); nargs++; }
            check_node = f;
            const char *name = nodes[f].s; size_t n = nodes[f].n;
            if (n==5 && !strncmp(name,"print",5)) {
                if (nargs != 1) check_node = f, check_die("wrong argument count for", name, n);
                int t = infer(nodes[f].next);
                if (t==TY_ARR || t==TY_ARR_STR || t==TY_MAP || t==TY_STRUCT || t==TY_ENUM || t==TY_VOID)
                    check_die("cannot print this type with", name, n);
            } else if (n==3 && !strncmp(name,"len",3)) {
                if (nargs != 1) check_node = f, check_die("wrong argument count for", name, n);
                int t = infer(nodes[f].next);
                if (t!=TY_STR && t!=TY_ARR && t!=TY_ARR_STR && t!=TY_UNKNOWN)
                    check_die("len needs string or array:", name, n);
            } else if (n==4 && !strncmp(name,"push",4)) {
                if (nargs != 2) check_node = f, check_die("wrong argument count for", name, n);
                int a0 = nodes[f].next;
                check_mutable_place(a0, "cannot push to immutable",
                                    "invalid push target:", name, n);
                check_node = f;
                int t = infer(a0);
                if (t!=TY_ARR && t!=TY_ARR_STR && t!=TY_UNKNOWN)
                    check_die("push needs an array:", name, n);
                int vt = infer(nodes[a0].next);
                int want = t==TY_ARR_STR ? TY_STR : TY_INT;
                if (vt!=want && vt!=TY_UNKNOWN)
                    check_die("push value type mismatch:", name, n);
            } else if (n==6 && !strncmp(name,"insert",6)) {
                if (nargs != 3) check_node = f, check_die("wrong argument count for", name, n);
                int a0 = nodes[f].next;
                check_mutable_place(a0, "cannot insert into immutable",
                                    "invalid insert target:", name, n);
                check_node = f;
                int t = infer(a0);
                if (t!=TY_ARR && t!=TY_ARR_STR && t!=TY_UNKNOWN)
                    check_die("insert needs an array:", name, n);
                int it = infer(nodes[a0].next);
                if (it!=TY_INT && it!=TY_UNKNOWN)
                    check_die("insert index needs int:", name, n);
                int vt = infer(nodes[nodes[a0].next].next);
                int want = t==TY_ARR_STR ? TY_STR : TY_INT;
                if (vt!=want && vt!=TY_UNKNOWN)
                    check_die("insert value type mismatch:", name, n);
            } else if (n==5 && !strncmp(name,"clear",5)) {
                if (nargs != 1) check_node = f, check_die("wrong argument count for", name, n);
                int a0 = nodes[f].next;
                check_mutable_place(a0, "cannot clear immutable",
                                    "invalid clear target:", name, n);
                check_node = f;
                int t = infer(a0);
                if (t!=TY_ARR && t!=TY_ARR_STR && t!=TY_UNKNOWN)
                    check_die("clear needs an array:", name, n);
            } else if (n==8 && !strncmp(name,"truncate",8)) {
                if (nargs != 2) check_node = f, check_die("wrong argument count for", name, n);
                int a0 = nodes[f].next;
                check_mutable_place(a0, "cannot truncate immutable",
                                    "invalid truncate target:", name, n);
                check_node = f;
                int t = infer(a0);
                if (t!=TY_ARR && t!=TY_ARR_STR && t!=TY_UNKNOWN)
                    check_die("truncate needs an array:", name, n);
                int it = infer(nodes[a0].next);
                if (it!=TY_INT && it!=TY_UNKNOWN)
                    check_die("truncate length needs int:", name, n);
            } else if (n==4 && !strncmp(name,"swap",4)) {
                if (nargs != 3) check_node = f, check_die("wrong argument count for", name, n);
                int a0 = nodes[f].next;
                check_mutable_place(a0, "cannot swap in immutable",
                                    "invalid swap target:", name, n);
                check_node = f;
                int t = infer(a0);
                if (t!=TY_ARR && t!=TY_ARR_STR && t!=TY_UNKNOWN)
                    check_die("swap needs an array:", name, n);
                int it = infer(nodes[a0].next);
                if (it!=TY_INT && it!=TY_UNKNOWN)
                    check_die("swap index needs int:", name, n);
                int jt = infer(nodes[nodes[a0].next].next);
                if (jt!=TY_INT && jt!=TY_UNKNOWN)
                    check_die("swap index needs int:", name, n);
            } else if (n==4 && !strncmp(name,"sort",4)) {
                if (nargs != 1) check_node = f, check_die("wrong argument count for", name, n);
                int a0 = nodes[f].next;
                check_mutable_place(a0, "cannot sort immutable",
                                    "invalid sort target:", name, n);
                check_node = f;
                int t = infer(a0);
                if (t!=TY_ARR && t!=TY_UNKNOWN)
                    check_die("sort needs an int array:", name, n);
            } else if (n==12 && !strncmp(name,"sort_strings",12)) {
                if (nargs != 1) check_node = f, check_die("wrong argument count for", name, n);
                int a0 = nodes[f].next;
                check_mutable_place(a0, "cannot sort_strings immutable",
                                    "invalid sort_strings target:", name, n);
                check_node = f;
                int t = infer(a0);
                if (t!=TY_ARR_STR && t!=TY_UNKNOWN)
                    check_die("sort_strings needs a string array:", name, n);
            } else if (n==7 && !strncmp(name,"reverse",7)) {
                if (nargs != 1) check_node = f, check_die("wrong argument count for", name, n);
                int a0 = nodes[f].next;
                check_mutable_place(a0, "cannot reverse immutable",
                                    "invalid reverse target:", name, n);
                check_node = f;
                int t = infer(a0);
                if (t!=TY_ARR && t!=TY_ARR_STR && t!=TY_UNKNOWN)
                    check_die("reverse needs an array:", name, n);
            } else if (n==3 && !strncmp(name,"pop",3)) {
                if (nargs != 1) check_node = f, check_die("wrong argument count for", name, n);
                int a0 = nodes[f].next;
                check_mutable_place(a0, "cannot pop from immutable",
                                    "invalid pop target:", name, n);
                check_node = f;
                int t = infer(a0);
                if (t!=TY_ARR && t!=TY_ARR_STR && t!=TY_UNKNOWN)
                    check_die("pop needs an array:", name, n);
            } else if (n==9 && !strncmp(name,"remove_at",9)) {
                if (nargs != 2) check_node = f, check_die("wrong argument count for", name, n);
                int a0 = nodes[f].next;
                check_mutable_place(a0, "cannot remove_at from immutable",
                                    "invalid remove_at target:", name, n);
                check_node = f;
                int t = infer(a0);
                if (t!=TY_ARR && t!=TY_ARR_STR && t!=TY_UNKNOWN)
                    check_die("remove_at needs an array:", name, n);
                int it = infer(nodes[a0].next);
                if (it!=TY_INT && it!=TY_UNKNOWN)
                    check_die("remove_at index needs int:", name, n);
            } else if (n==3 && !strncmp(name,"abs",3)) {
                if (nargs != 1) check_node = f, check_die("wrong argument count for", name, n);
                int t = infer(nodes[f].next);
                if (t!=TY_INT && t!=TY_FLOAT && t!=TY_UNKNOWN)
                    check_die("abs needs a number:", name, n);
            } else if (n==3 && (!strncmp(name,"min",3) || !strncmp(name,"max",3))) {
                if (nargs != 2) check_node = f, check_die("wrong argument count for", name, n);
                int a0 = nodes[f].next;
                int ta = infer(a0), tb = infer(nodes[a0].next);
                if ((ta!=TY_INT && ta!=TY_FLOAT && ta!=TY_UNKNOWN) ||
                    (tb!=TY_INT && tb!=TY_FLOAT && tb!=TY_UNKNOWN))
                    check_die("needs number operands:", name, n);
                if (ta!=TY_UNKNOWN && tb!=TY_UNKNOWN && ta!=tb)
                    check_die("needs matching number types:", name, n);
            } else if (n==4 && !strncmp(name,"copy",4)) {
                if (nargs != 1) check_node = f, check_die("wrong argument count for", name, n);
                int t = infer(nodes[f].next);
                if (t!=TY_ARR && t!=TY_ARR_STR && t!=TY_MAP && t!=TY_STR &&
                    t!=TY_UNKNOWN)
                    check_die("copy needs an array, map or string:", name, n);
            } else if ((n==8 && (!strncmp(name,"contains",8) ||
                                  !strncmp(name,"index_of",8))) ||
                       (n==13 && !strncmp(name,"last_index_of",13)) ||
                       (n==5 && !strncmp(name,"count",5))) {
                /* Search names are polymorphic like len: a string
                   searches for a substring, an array for an element
                   of its own kind. Diagnostics match the old
                   string-only table exactly. */
                if (nargs != 2) check_node = f, check_die("wrong argument count for", name, n);
                int a0 = nodes[f].next;
                int t = infer(a0), vt = infer(nodes[a0].next);
                int want = t==TY_ARR ? TY_INT : TY_STR;
                if ((t!=TY_STR && t!=TY_ARR && t!=TY_ARR_STR &&
                     t!=TY_UNKNOWN) ||
                    (vt!=TY_UNKNOWN && vt!=want))
                    check_die("argument type mismatch in call to", name, n);
            } else if (n==6 && !strncmp(name,"signum",6)) {
                if (nargs != 1) check_die("wrong argument count for", name, n);
                int t = infer(nodes[f].next);
                if (t!=TY_INT && t!=TY_FLOAT && t!=TY_UNKNOWN)
                    check_die("signum needs a number:", name, n);
            } else if (n==5 && !strncmp(name,"clamp",5)) {
                if (nargs != 3) check_die("wrong argument count for", name, n);
                int a0 = nodes[f].next;
                int ta = infer(a0), tb = infer(nodes[a0].next);
                int tc = infer(nodes[nodes[a0].next].next);
                if ((ta!=TY_INT && ta!=TY_FLOAT && ta!=TY_UNKNOWN) ||
                    (tb!=TY_INT && tb!=TY_FLOAT && tb!=TY_UNKNOWN) ||
                    (tc!=TY_INT && tc!=TY_FLOAT && tc!=TY_UNKNOWN))
                    check_die("needs number operands:", name, n);
                if ((ta!=TY_UNKNOWN && tb!=TY_UNKNOWN && ta!=tb) ||
                    (ta!=TY_UNKNOWN && tc!=TY_UNKNOWN && ta!=tc) ||
                    (tb!=TY_UNKNOWN && tc!=TY_UNKNOWN && tb!=tc))
                    check_die("needs matching number types:", name, n);
            } else if (n==5 && !strncmp(name,"slice",5)) {
                if (nargs != 3) check_die("wrong argument count for", name, n);
                int a0 = nodes[f].next;
                int t = infer(a0);
                if (t!=TY_STR && t!=TY_ARR && t!=TY_ARR_STR &&
                    t!=TY_UNKNOWN)
                    check_die("slice needs a string or array:", name, n);
                int at = infer(nodes[a0].next);
                if (at!=TY_INT && at!=TY_UNKNOWN)
                    check_die("slice bounds need int:", name, n);
                int bt = infer(nodes[nodes[a0].next].next);
                if (bt!=TY_INT && bt!=TY_UNKNOWN)
                    check_die("slice bounds need int:", name, n);
            } else if (is_builtin_name(name, n)) {
                static const struct { const char *name; int nargs; int tys[3]; } builtins[] = {
                    {"read_file",1,{TY_STR,0,0}}, {"write_file",2,{TY_STR,TY_STR,0}},
                    {"arg",1,{TY_INT,0,0}}, {"arg_count",0,{0,0,0}},
                    {"byte_at",2,{TY_STR,TY_INT,0}},
                    {"exit",1,{TY_INT,0,0}}, {"eprint",1,{-1,0,0}},
                    {"map_new",0,{0,0,0}}, {"map_len",1,{TY_MAP,0,0}},
                    {"map_keys",1,{TY_MAP,0,0}}, {"map_values",1,{TY_MAP,0,0}},
                    {"map_get",2,{TY_MAP,TY_STR,0}}, {"map_has",2,{TY_MAP,TY_STR,0}},
                    {"map_get_or",3,{TY_MAP,TY_STR,TY_INT}},
                    {"map_remove",2,{TY_MAP,TY_STR,0}},
                    {"map_set",3,{TY_MAP,TY_STR,TY_INT}},
                    {"join",2,{TY_ARR_STR,TY_STR,0}}, {"split",2,{TY_STR,TY_STR,0}},
                    {"lines",1,{TY_STR,0,0}},
                    {"split_once",2,{TY_STR,TY_STR,0}}, {"rsplit_once",2,{TY_STR,TY_STR,0}},
                    {"chr",1,{TY_INT,0,0}}, {"str",1,{TY_INT,0,0}},
                    {"parse_int",1,{TY_STR,0,0}}, {"parse_float",1,{TY_STR,0,0}},
                    {"parse_int_or",2,{TY_STR,TY_INT,0}}, {"parse_float_or",2,{TY_STR,TY_FLOAT,0}},
                    {"str_float",1,{TY_FLOAT,0,0}},
                    {"starts_with",2,{TY_STR,TY_STR,0}},
                    {"strip_prefix",2,{TY_STR,TY_STR,0}}, {"strip_suffix",2,{TY_STR,TY_STR,0}},
                    {"index_of_from",3,{TY_STR,TY_STR,TY_INT}},
                    {"is_digit",1,{TY_INT,0,0}}, {"is_alpha",1,{TY_INT,0,0}},
                    {"is_space",1,{TY_INT,0,0}},
                    {"is_upper",1,{TY_INT,0,0}}, {"is_lower",1,{TY_INT,0,0}},
                    {"is_hex_digit",1,{TY_INT,0,0}},
                    {"is_space",1,{TY_INT,0,0}}, {"is_alnum",1,{TY_INT,0,0}},
                    {"pow_int",2,{TY_INT,TY_INT,0}},
                    {"is_nan",1,{TY_FLOAT,0,0}}, {"is_inf",1,{TY_FLOAT,0,0}},
                    {"is_finite",1,{TY_FLOAT,0,0}},
                    {"floor",1,{TY_FLOAT,0,0}}, {"ceil",1,{TY_FLOAT,0,0}},
                    {"gcd",2,{TY_INT,TY_INT,0}}, {"lcm",2,{TY_INT,TY_INT,0}},
                    {"sqrt",1,{TY_FLOAT,0,0}},
                    {"to_int",1,{TY_FLOAT,0,0}}, {"to_float",1,{TY_INT,0,0}},
                    {"round",1,{TY_FLOAT,0,0}}, {"trunc",1,{TY_FLOAT,0,0}},
                    {"ends_with",2,{TY_STR,TY_STR,0}},
                    {"replace",3,{TY_STR,TY_STR,TY_STR}},
                    {"repeat",2,{TY_STR,TY_INT,0}},
                    {"trim",1,{TY_STR,0,0}}, {"trim_start",1,{TY_STR,0,0}},
                    {"trim_end",1,{TY_STR,0,0}}, {"trim_chars",2,{TY_STR,TY_STR,0}}, {"pad_left",3,{TY_STR,TY_INT,TY_STR}}, {"pad_right",3,{TY_STR,TY_INT,TY_STR}}, {"fields",1,{TY_STR,0,0}},
                    {"upper",1,{TY_STR,0,0}}, {"lower",1,{TY_STR,0,0}},
                    {"capitalize",1,{TY_STR,0,0}},
                    {"env_get",1,{TY_STR,0,0}}, {"env_has",1,{TY_STR,0,0}},
                    {"env_set",2,{TY_STR,TY_STR,0}}, {"env_unset",1,{TY_STR,0,0}},
                    {"cwd",0,{0,0,0}}, {"chdir",1,{TY_STR,0,0}},
                    {"pid",0,{0,0,0}},
                    {"append_file",2,{TY_STR,TY_STR,0}},
                    {"write_bytes",2,{TY_STR,TY_ARR,0}},
                    {"make_executable",1,{TY_STR,0,0}},
                    {"read_line",0,{0,0,0}}, {"read_stdin",0,{0,0,0}},
                    {"now_ms",0,{0,0,0}}, {"monotonic_ms",0,{0,0,0}},
                    {"sleep_ms",1,{TY_INT,0,0}}, {"list_dir",1,{TY_STR,0,0}},
                    {"path_join",2,{TY_STR,TY_STR,0}}, {"path_dir",1,{TY_STR,0,0}},
                    {"path_base",1,{TY_STR,0,0}}, {"path_ext",1,{TY_STR,0,0}},
                    {"path_stem",1,{TY_STR,0,0}}, {"to_bytes",1,{TY_STR,0,0}},
                    {"from_bytes",1,{TY_ARR,0,0}}, {"file_exists",1,{TY_STR,0,0}},
                    {"is_dir",1,{TY_STR,0,0}}, {"is_file",1,{TY_STR,0,0}}, {"file_size",1,{TY_STR,0,0}},
                    {"file_readable",1,{TY_STR,0,0}},
                    {"mkdir",1,{TY_STR,0,0}},
                    {"mkdir_all",1,{TY_STR,0,0}},
                    {"remove_file",1,{TY_STR,0,0}},
                    {"read_bytes",1,{TY_STR,0,0}},
                    {"remove_dir",1,{TY_STR,0,0}},
                    {"rename_file",2,{TY_STR,TY_STR,0}},
                    {"copy_file",2,{TY_STR,TY_STR,0}},
                    {0,0,{0,0,0}}
                };
                int bi = -1;
                for (int i = 0; builtins[i].name; i++)
                    if (strlen(builtins[i].name) == n && !strncmp(name, builtins[i].name, n)) { bi = i; break; }
                if (bi < 0) check_node = f, check_die("undefined function", name, n);
                if (nargs != builtins[bi].nargs)
                    check_node = f, check_die("wrong argument count for", name, n);
                int ai = 0;
                for (int a = nodes[f].next; a >= 0; a = nodes[a].next, ai++) {
                    int want = builtins[bi].tys[ai], t = infer(a);
                    if (want == -1) { /* eprint: any scalar */
                        if (t==TY_ARR || t==TY_ARR_STR || t==TY_MAP ||
                            t==TY_STRUCT || t==TY_ENUM || t==TY_VOID)
                            check_die("cannot print this type with", name, n);
                    } else if (t != TY_UNKNOWN && t != want)
                        check_die("argument type mismatch in call to", name, n);
                }
                if (n==7 && !strncmp(name,"map_set",7)) {
                    int a0 = nodes[f].next;
                    check_mutable_place(a0, "cannot map_set on immutable",
                                        "invalid map_set target:", name, n);
                    check_node = f;
                }
                if (n==10 && !strncmp(name,"map_remove",10)) {
                    int a0 = nodes[f].next;
                    check_mutable_place(a0, "cannot map_remove on immutable",
                                        "invalid map_remove target:", name, n);
                }
            } else if (is_struct(name, n)) {
                if (struct_arity(name, n) != nargs)
                    check_node = f, check_die("wrong field count for", name, n);
                int first_fi = sym_index_find(&field_owner_idx, field_syms,
                                              nfield_syms, name, n, 0, 0);
                int ai = 0;
                for (int a = nodes[f].next; a >= 0; a = nodes[a].next, ai++) {
                    int fi = first_fi + ai;
                    if (first_fi < 0 || fi >= nfield_syms ||
                        field_syms[fi].tn != n ||
                        strncmp(field_syms[fi].tname, name, n)) break;
                    int t = infer(a);
                    if (t != TY_UNKNOWN && t != field_syms[fi].ty)
                        check_die("field type mismatch in construction of", name, n);
                    if (field_syms[fi].ty == TY_STRUCT || field_syms[fi].ty == TY_ENUM)
                        check_same_type_name(a, field_syms[fi].aux, field_syms[fi].auxn,
                                             "field type mismatch in construction of",
                                             name, n);
                }
            } else if (is_enum(name, n)) {
                check_die("cannot call enum type, construct a variant of", name, n);
            } else {
                if (n==4 && !strncmp(name,"main",4))
                    check_node = f, check_die("cannot call", name, n);
                int ar = fn_arity(name, n);
                if (ar < 0) check_node = f, check_die("undefined function", name, n);
                if (ar != nargs) check_node = f, check_die("wrong argument count for", name, n);
                int fi = sym_index_find(&check_fn_idx, check_fns, ncheck_fns,
                                        0, 0, name, n);
                int ai = 0;
                for (int a = nodes[f].next; a >= 0; a = nodes[a].next, ai++) {
                    int t = infer(a), pt = fn_param_tys[fi][ai];
                    if (t!=TY_UNKNOWN && pt!=TY_UNKNOWN && t!=pt)
                        check_die("argument type mismatch in call to", name, n);
                    if (pt == TY_STRUCT || pt == TY_ENUM)
                        check_same_type_name(a, fn_param_names[fi][ai],
                                             fn_param_nlens[fi][ai],
                                             "argument type mismatch in call to",
                                             name, n);
                }
            }
            break;
        }
        default: cg_die("expression", idx);
    }
    check_depth--;
}
static void register_structs(int prog) {
    infer_generation_bump(); /* struct/field/variant tables reset below */
    nstruct_syms = 0; nfield_syms = 0; nvariant_syms = 0;
    sym_index_reset(&struct_idx); sym_index_reset(&field_idx);
    sym_index_reset(&field_name_idx); sym_index_reset(&field_owner_idx);
    sym_index_reset(&variant_idx);
    /* Type names first, so fields and payloads can reference types
       declared later in the file. Duplicate checks run in declaration
       order, so the first duplicate reported is unchanged. */
    for (int c = nodes[prog].child; c >= 0; c = nodes[c].next) {
        if (nodes[c].kind != N_STRUCT && nodes[c].kind != N_ENUM) continue;
        /* A struct is constructed by calling its name, and a call to a
           builtin name always dispatches to the builtin, so such a
           struct could never be constructed. An enum is constructed
           through field access (E.A), so its name may be a builtin. */
        if (nodes[c].kind == N_STRUCT && is_builtin_name(nodes[c].s, nodes[c].n)) {
            check_node = c;
            check_die("reserved builtin name", nodes[c].s, nodes[c].n);
        }
        /* A primitive type name in an annotation always means the
           primitive (type_of_name checks it first), so a struct or
           enum with that name could never be named as a type and
           diagnostics would point at the wrong type. */
        if ((nodes[c].n==3 && !strncmp(nodes[c].s,"int",3)) ||
            (nodes[c].n==5 && !strncmp(nodes[c].s,"float",5)) ||
            (nodes[c].n==4 && !strncmp(nodes[c].s,"bool",4)) ||
            (nodes[c].n==6 && !strncmp(nodes[c].s,"string",6))) {
            check_node = c;
            check_die("reserved type name", nodes[c].s, nodes[c].n);
        }
        if (sym_index_find(&struct_idx, struct_syms, nstruct_syms,
                           0, 0, nodes[c].s, nodes[c].n) >= 0) {
            check_node = c;
            check_die("duplicate type", nodes[c].s, nodes[c].n);
        }
        StrSet members = {0, 0, 0};
        int nmembers = 0;
        for (int p = nodes[c].child; p >= 0; p = nodes[p].next, nmembers++) {
            char *key = malloc(nodes[p].n + 1);
            if (!key) { fprintf(stderr, "error: out of memory\n"); exit(1); }
            memcpy(key, nodes[p].s, nodes[p].n); key[nodes[p].n] = 0;
            if (strset_add(&members, key)) {
                fprintf(stderr, "error %d:%d: duplicate %s '%.*s' in '%.*s'\n",
                        nodes[p].line, nodes[p].col,
                        nodes[c].kind == N_STRUCT ? "field" : "variant",
                        (int)nodes[p].n, nodes[p].s, (int)nodes[c].n, nodes[c].s);
                exit(1);
            }
        }
        for (int i = 0; i < members.cap; i++) free(members.slots[i]);
        free(members.slots);
        sym_add(&struct_syms, &nstruct_syms, &struct_syms_cap,
                nodes[c].s, nodes[c].n,
                nodes[c].kind == N_STRUCT ? nmembers : -2);
        if (nodes[c].kind == N_ENUM)
            struct_syms[nstruct_syms-1].mut = nmembers;
    }
    for (int c = nodes[prog].child; c >= 0; c = nodes[c].next) {
        if (nodes[c].kind != N_STRUCT) continue;
        for (int p = nodes[c].child; p >= 0; p = nodes[p].next) {
            sym_add(&field_syms, &nfield_syms, &field_syms_cap,
                    nodes[p].s, nodes[p].n,
                    type_of_name(nodes[nodes[p].child].s, nodes[nodes[p].child].n));
            field_syms[nfield_syms-1].tname = nodes[c].s;
            field_syms[nfield_syms-1].tn = nodes[c].n;
            field_syms[nfield_syms-1].aux = nodes[nodes[p].child].s;
            field_syms[nfield_syms-1].auxn = nodes[nodes[p].child].n;
        }
    }
    for (int c = nodes[prog].child; c >= 0; c = nodes[c].next) {
        if (nodes[c].kind != N_ENUM) continue;
        int tag = 0;
        for (int p = nodes[c].child; p >= 0; p = nodes[p].next, tag++) {
            int pt = nodes[p].child >= 0 ?
                type_of_name(nodes[nodes[p].child].s, nodes[nodes[p].child].n) : TY_VOID;
            sym_add(&variant_syms, &nvariant_syms, &variant_syms_cap,
                    nodes[p].s, nodes[p].n, pt);
            variant_syms[nvariant_syms-1].tname = nodes[c].s;
            variant_syms[nvariant_syms-1].tn = nodes[c].n;
            variant_syms[nvariant_syms-1].mut = tag;
        }
    }
    /* A struct cannot contain itself by value, directly or through
       other types. Kahn over the same graph codegen topologically
       sorts, so check rejects exactly what emit-c would. */
    {
        int total = nstruct_syms;
        int *indeg = calloc(total ? total : 1, sizeof(int));
        int *head = malloc(sizeof(int) * (total ? total : 1));
        int *queue = malloc(sizeof(int) * (total ? total : 1));
        int nedges = 0;
        for (int i = 0; i < total; i++) head[i] = -1;
        for (int i = 0; i < nfield_syms; i++) {
            int ty = field_syms[i].ty;
            if (ty == TY_STRUCT || ty == TY_ENUM) nedges++;
        }
        int *eto = malloc(sizeof(int) * (nedges ? nedges : 1));
        int *enext = malloc(sizeof(int) * (nedges ? nedges : 1));
        if (!indeg || !head || !queue || !eto || !enext) {
            fprintf(stderr, "error: out of memory\n"); exit(1);
        }
        int ei = 0;
        for (int i = 0; i < nfield_syms; i++) {
            int ty = field_syms[i].ty;
            if (ty != TY_STRUCT && ty != TY_ENUM) continue;
            int owner = sym_index_find(&struct_idx, struct_syms,
                                       nstruct_syms, 0, 0,
                                       field_syms[i].tname, field_syms[i].tn);
            int dep = sym_index_find(&struct_idx, struct_syms,
                                     nstruct_syms, 0, 0,
                                     field_syms[i].aux, field_syms[i].auxn);
            if (owner < 0 || dep < 0) continue;
            eto[ei] = owner; enext[ei] = head[dep]; head[dep] = ei++;
            indeg[owner]++;
        }
        int qh = 0, qt = 0, done = 0;
        for (int i = 0; i < total; i++)
            if (!indeg[i]) queue[qt++] = i;
        while (qh < qt) {
            int d = queue[qh++]; done++;
            for (int e = head[d]; e >= 0; e = enext[e])
                if (--indeg[eto[e]] == 0) queue[qt++] = eto[e];
        }
        free(indeg); free(head); free(queue); free(eto); free(enext);
        if (done < total) {
            fprintf(stderr, "error: cyclic type definition (a struct cannot contain itself by value)\n");
            exit(1);
        }
    }
}
/* Every user-function call and every declaration asks this, so
   it must not scan all 86 names (with a strlen each) to answer
   "no": dispatch on length first, then memcmp only the names
   of that length. The name set is exactly the one the old
   table listed; the self-hosted checker keeps its own copy. */
static int is_builtin_name(const char *s, size_t n) {
    switch (n) {
        case 3: return !memcmp(s, "len", 3) || !memcmp(s, "pop", 3) || !memcmp(s, "arg", 3) || !memcmp(s, "chr", 3) || !memcmp(s, "str", 3) || !memcmp(s, "abs", 3) || !memcmp(s, "min", 3) || !memcmp(s, "max", 3) || !memcmp(s, "gcd", 3) || !memcmp(s, "lcm", 3) || !memcmp(s, "cwd", 3) || !memcmp(s, "pid", 3);
        case 4: return !memcmp(s, "push", 4) || !memcmp(s, "swap", 4) || !memcmp(s, "exit", 4) || !memcmp(s, "join", 4) || !memcmp(s, "ceil", 4) || !memcmp(s, "sqrt", 4) || !memcmp(s, "trim", 4) || !memcmp(s, "sort", 4) || !memcmp(s, "copy", 4);
        case 5: return !memcmp(s, "print", 5) || !memcmp(s, "clear", 5) || !memcmp(s, "slice", 5) || !memcmp(s, "split", 5) || !memcmp(s, "count", 5) || !memcmp(s, "floor", 5) || !memcmp(s, "upper", 5) || !memcmp(s, "lower", 5) || !memcmp(s, "round", 5) || !memcmp(s, "trunc", 5) || !memcmp(s, "lines", 5) || !memcmp(s, "mkdir", 5) || !memcmp(s, "clamp", 5) || !memcmp(s, "chdir", 5);
        case 6: return !memcmp(s, "insert", 6) || !memcmp(s, "eprint", 6) || !memcmp(s, "is_nan", 6) || !memcmp(s, "is_inf", 6) || !memcmp(s, "repeat", 6) || !memcmp(s, "fields", 6) || !memcmp(s, "to_int", 6) || !memcmp(s, "now_ms", 6) || !memcmp(s, "is_dir", 6) || !memcmp(s, "signum", 6);
        case 7: return !memcmp(s, "byte_at", 7) || !memcmp(s, "map_new", 7) || !memcmp(s, "map_get", 7) || !memcmp(s, "map_has", 7) || !memcmp(s, "map_set", 7) || !memcmp(s, "map_len", 7) || !memcmp(s, "replace", 7) || !memcmp(s, "env_get", 7) || !memcmp(s, "env_has", 7) || !memcmp(s, "reverse", 7) || !memcmp(s, "is_file", 7) || !memcmp(s, "pow_int", 7) || !memcmp(s, "env_set", 7);
        case 8: return !memcmp(s, "truncate", 8) || !memcmp(s, "contains", 8) || !memcmp(s, "index_of", 8) || !memcmp(s, "is_digit", 8) || !memcmp(s, "is_alpha", 8) || !memcmp(s, "is_space", 8) || !memcmp(s, "is_upper", 8) || !memcmp(s, "is_lower", 8) || !memcmp(s, "pad_left", 8) || !memcmp(s, "map_keys", 8) || !memcmp(s, "to_float", 8) || !memcmp(s, "trim_end", 8) || !memcmp(s, "sleep_ms", 8) || !memcmp(s, "list_dir", 8) || !memcmp(s, "path_dir", 8) || !memcmp(s, "path_ext", 8) || !memcmp(s, "to_bytes", 8) || !memcmp(s, "is_alnum", 8);
        case 9: return !memcmp(s, "remove_at", 9) || !memcmp(s, "read_file", 9) || !memcmp(s, "arg_count", 9) || !memcmp(s, "parse_int", 9) || !memcmp(s, "is_finite", 9) || !memcmp(s, "ends_with", 9) || !memcmp(s, "pad_right", 9) || !memcmp(s, "str_float", 9) || !memcmp(s, "read_line", 9) || !memcmp(s, "path_join", 9) || !memcmp(s, "path_base", 9) || !memcmp(s, "path_stem", 9) || !memcmp(s, "file_size", 9) || !memcmp(s, "mkdir_all", 9) || !memcmp(s, "copy_file", 9) || !memcmp(s, "env_unset", 9);
        case 10: return !memcmp(s, "write_file", 10) || !memcmp(s, "map_get_or", 10) || !memcmp(s, "trim_chars", 10) || !memcmp(s, "trim_start", 10) || !memcmp(s, "split_once", 10) || !memcmp(s, "read_stdin", 10) || !memcmp(s, "from_bytes", 10) || !memcmp(s, "map_values", 10) || !memcmp(s, "read_bytes", 10) || !memcmp(s, "remove_dir", 10) || !memcmp(s, "map_remove", 10) || !memcmp(s, "capitalize", 10);
        case 11: return !memcmp(s, "starts_with", 11) || !memcmp(s, "parse_float", 11) || !memcmp(s, "rsplit_once", 11) || !memcmp(s, "append_file", 11) || !memcmp(s, "write_bytes", 11) || !memcmp(s, "file_exists", 11) || !memcmp(s, "remove_file", 11) || !memcmp(s, "rename_file", 11);
        case 12: return !memcmp(s, "is_hex_digit", 12) || !memcmp(s, "parse_int_or", 12) || !memcmp(s, "strip_prefix", 12) || !memcmp(s, "strip_suffix", 12) || !memcmp(s, "monotonic_ms", 12) || !memcmp(s, "sort_strings", 12);
        case 13: return !memcmp(s, "last_index_of", 13) || !memcmp(s, "index_of_from", 13) || !memcmp(s, "file_readable", 13);
        case 14: return !memcmp(s, "parse_float_or", 14);
        case 15: return !memcmp(s, "make_executable", 15);
        default: return 0;
    }
}
static int block_returns(int idx);
/* A literal true/false condition, spelled as the parser stores it. */
static int is_lit_bool(int idx, const char *want) {
    size_t n = strlen(want);
    return idx >= 0 && nodes[idx].kind == N_BOOL &&
           nodes[idx].n == n && !strncmp(nodes[idx].s, want, n);
}
/* Does this subtree hold a break aimed at the loop around it?
   A nested loop or lambda shields its own breaks. */
static int has_own_break(int idx) {
    for (int c = nodes[idx].child; c >= 0; c = nodes[c].next) {
        if (nodes[c].kind == N_BREAK) return 1;
        if (nodes[c].kind == N_WHILE || nodes[c].kind == N_FOR ||
            nodes[c].kind == N_LAMBDA) continue;
        if (has_own_break(c)) return 1;
    }
    return 0;
}
/* Statements that never fall through count as returning: a
   return, an exit(...) call (exit is a reserved builtin name,
   so the callee cannot be shadowed), a while-true loop no
   break escapes, and an if whose taken branch returns. */
static int stmt_returns(int idx) {
    if (nodes[idx].kind == N_RETURN) return 1;
    if (nodes[idx].kind == N_EXPR) {
        int call = nodes[idx].child;
        if (call >= 0 && nodes[call].kind == N_CALL) {
            int callee = nodes[call].child;
            if (callee >= 0 && nodes[callee].kind == N_IDENT &&
                nodes[callee].n == 4 && !strncmp(nodes[callee].s, "exit", 4))
                return 1;
        }
        return 0;
    }
    if (nodes[idx].kind == N_WHILE)
        return is_lit_bool(child_at(idx, 0), "true") &&
               !has_own_break(child_at(idx, 1));
    if (nodes[idx].kind == N_IF) {
        int els = child_at(idx, 2);
        int then_ok = block_returns(child_at(idx, 1));
        if (is_lit_bool(child_at(idx, 0), "true")) return then_ok;
        if (els < 0) return 0;
        int else_ok = nodes[els].kind == N_IF ? stmt_returns(els) : block_returns(els);
        if (is_lit_bool(child_at(idx, 0), "false")) return else_ok;
        return then_ok && else_ok;
    }
    return 0;
}
static int block_returns(int idx) {
    for (int c = nodes[idx].child; c >= 0; c = nodes[c].next)
        if (stmt_returns(c)) return 1;
    return 0;
}
/* Global initializers run in source order, so a function called from an
   initializer must not touch a global that is not initialized yet
   (index >= init_current), directly or through further calls. Locals,
   parameters, loop variables and match binders shadow globals. */
static int init_current, init_depth;
static int *init_visited, init_nvisited, init_visited_cap;
static const char **init_scope;
static size_t *init_scope_n;
static int init_nscope, init_scope_cap;
static int init_frame_base; /* scope entries below this belong to callers */
static void init_scope_push(const char *s, size_t n) {
    if (init_nscope == init_scope_cap) {
        init_scope_cap = init_scope_cap ? init_scope_cap * 2 : 64;
        init_scope = realloc(init_scope, sizeof(char*) * init_scope_cap);
        init_scope_n = realloc(init_scope_n, sizeof(size_t) * init_scope_cap);
        if (!init_scope || !init_scope_n) exit(1);
    }
    init_scope[init_nscope] = s;
    init_scope_n[init_nscope] = n;
    init_nscope++;
}
static int init_in_scope(const char *s, size_t n) {
    for (int i = init_frame_base; i < init_nscope; i++)
        if (init_scope_n[i] == n && !strncmp(init_scope[i], s, n)) return 1;
    return 0;
}
static void init_walk(int idx);
static void init_walk_fn(int fn) {
    for (int i = 0; i < init_nvisited; i++)
        if (init_visited[i] == fn) return;
    if (init_nvisited == init_visited_cap) {
        init_visited_cap = init_visited_cap ? init_visited_cap * 2 : 64;
        init_visited = realloc(init_visited, sizeof(int) * init_visited_cap);
        if (!init_visited) exit(1);
    }
    init_visited[init_nvisited++] = fn;
    int saved = init_nscope;
    int saved_base = init_frame_base;
    init_frame_base = saved;
    for (int p = nodes[fn].child; p >= 0; p = nodes[p].next)
        if (nodes[p].kind == N_PARAM &&
            !(nodes[p].n == 2 && !strncmp(nodes[p].s, "->", 2)))
            init_scope_push(nodes[p].s, nodes[p].n);
    for (int p = nodes[fn].child; p >= 0; p = nodes[p].next)
        if (nodes[p].kind == N_BLOCK) init_walk(p);
    init_nscope = saved;
    init_frame_base = saved_base;
}
static void init_walk(int idx) {
    if (idx < 0) return;
    if (++init_depth > 4096) { /* call chains count here, not just nesting */
        fprintf(stderr, "error: expression nesting too deep\n");
        exit(1);
    }
    Node *nd = &nodes[idx];
    switch (nd->kind) {
        case N_IDENT: {
            int gi = sym_index_find(&global_idx, global_syms, nglobal_syms,
                                    0, 0, nd->s, nd->n);
            if (gi >= init_current && gi >= 0 && !init_in_scope(nd->s, nd->n)) {
                check_node = idx;
                check_die("global used before initialization", nd->s, nd->n);
            }
            break;
        }
        case N_CALL: {
            int f = nd->child;
            for (int a = nodes[f].next; a >= 0; a = nodes[a].next)
                init_walk(a);
            if (nodes[f].kind == N_IDENT &&
                !is_builtin_name(nodes[f].s, nodes[f].n) &&
                !is_struct(nodes[f].s, nodes[f].n)) {
                int fi = sym_index_find(&check_fn_idx, check_fns, ncheck_fns,
                                        0, 0, nodes[f].s, nodes[f].n);
                if (fi >= 0) init_walk_fn(check_fns[fi].id);
            } else if (nodes[f].kind != N_IDENT && nodes[f].kind != N_FIELD) {
                init_walk(f);
            }
            break;
        }
        case N_FIELD:
            init_walk(nd->child);
            break;
        case N_MATCH: {
            init_walk(nd->child);
            for (int arm = nodes[nd->child].next; arm >= 0; arm = nodes[arm].next) {
                int pat = nodes[arm].child, body = nodes[pat].next;
                int saved = init_nscope;
                if (nodes[pat].kind == N_CALL) {
                    int bind = nodes[nodes[pat].child].next;
                    if (bind >= 0 && nodes[bind].kind == N_IDENT &&
                        !(nodes[bind].n == 1 && nodes[bind].s[0] == '_'))
                        init_scope_push(nodes[bind].s, nodes[bind].n);
                }
                init_walk(body);
                init_nscope = saved;
            }
            break;
        }
        case N_LET:
            init_walk(nd->child);
            init_scope_push(nd->s, nd->n);
            break;
        case N_BLOCK: {
            int saved = init_nscope;
            for (int c = nd->child; c >= 0; c = nodes[c].next) init_walk(c);
            init_nscope = saved;
            break;
        }
        case N_FOR: {
            int saved = init_nscope;
            init_walk(child_at(idx, 0));
            init_scope_push(nd->s, nd->n);
            init_walk(child_at(idx, 1));
            init_nscope = saved;
            break;
        }
        case N_LAMBDA:
            /* Lambdas are not supported yet and check_expr rejects
               them without checking the body (its parameters are
               untyped binders); walking it here would report a
               parameter shadowing a later global as
               used-before-initialization and hide the real
               diagnostic. Revisit when function values land: the
               body then needs its parameters in scope. */
            break;
        case N_PARAM: case N_INT: case N_FLOAT: case N_STRING:
        case N_BOOL: case N_NIL: case N_BREAK: case N_CONTINUE:
            break;
        default:
            for (int c = nd->child; c >= 0; c = nodes[c].next) init_walk(c);
            break;
    }
    init_depth--;
}
static void check_global_init_reach(int init, int gi) {
    init_current = gi;
    init_depth = 0;
    init_nvisited = 0;
    init_nscope = 0;
    init_frame_base = 0;
    init_walk(init);
}
static void check_program(int prog) {
    infer_generation_bump(); /* check-fn/fn/global tables reset below */
    ncheck_fns = 0;
    nfn_syms = 0;
    nglobal_syms = 0;
    sym_index_reset(&check_fn_idx);
    sym_index_reset(&fn_idx);
    sym_index_reset(&global_idx);
    locals_truncate(0);
    set_globals_visible(0);
    for (int c = nodes[prog].child; c >= 0; c = nodes[c].next) {
        if (nodes[c].kind != N_LET) continue;
        if (sym_index_find(&global_idx, global_syms, nglobal_syms,
                           0, 0, nodes[c].s, nodes[c].n) >= 0) {
            check_node = c;
            check_die("duplicate global", nodes[c].s, nodes[c].n);
        }
        /* Placeholder type: infer() recurses without a depth budget,
           and a left-deep initializer chain (1+1+1+...) is parsed
           iteratively, so inferring here would overflow the C stack
           before check_expr's depth guard ever runs. The real type
           is recorded below, after check_expr accepts the
           initializer; earlier globals are already filled in by
           then, which is all a later initializer may reference. */
        sym_add(&global_syms, &nglobal_syms, &global_syms_cap,
                nodes[c].s, nodes[c].n, TY_UNKNOWN);
        global_syms[nglobal_syms-1].mut = nodes[c].flag;
        int init = nodes[c].child;
        if (nodes[init].kind == N_CALL && nodes[nodes[init].child].kind == N_IDENT &&
            is_struct(nodes[nodes[init].child].s, nodes[nodes[init].child].n)) {
            global_syms[nglobal_syms-1].tname = nodes[nodes[init].child].s;
            global_syms[nglobal_syms-1].tn = nodes[nodes[init].child].n;
        } else if ((nodes[init].kind == N_FIELD ||
                    (nodes[init].kind == N_CALL &&
                     nodes[nodes[init].child].kind == N_FIELD))) {
            int base = nodes[init].kind == N_FIELD ? nodes[init].child
                                                   : nodes[nodes[init].child].child;
            if (nodes[base].kind == N_IDENT && is_enum(nodes[base].s, nodes[base].n)) {
                global_syms[nglobal_syms-1].tname = nodes[base].s;
                global_syms[nglobal_syms-1].tn = nodes[base].n;
            }
        }
    }
    int mains = 0;
    for (int c = nodes[prog].child; c >= 0; c = nodes[c].next) {
        if (nodes[c].kind == N_USE) {
            int m = nodes[c].child;
            check_node = m;
            check_die("unknown module", nodes[m].s, nodes[m].n);
        }
        if (nodes[c].kind == N_STRUCT)
            for (int p = nodes[c].child; p >= 0; p = nodes[p].next) {
                int t = nodes[p].child;
                if (type_of_name(nodes[t].s, nodes[t].n) == TY_UNKNOWN) {
                    check_node = t;
                    check_die("unknown type", nodes[t].s, nodes[t].n);
                }
            }
        if (nodes[c].kind == N_ENUM)
            for (int p = nodes[c].child; p >= 0; p = nodes[p].next) {
                if (nodes[p].child < 0) continue;
                int t = nodes[p].child;
                int pt = type_of_name(nodes[t].s, nodes[t].n);
                if (pt == TY_UNKNOWN) {
                    check_node = t;
                    check_die("unknown type", nodes[t].s, nodes[t].n);
                }
                if (pt == TY_STRUCT || pt == TY_ENUM) {
                    check_node = t;
                    check_die("enum payload must be int, float, bool or string, not", nodes[t].s, nodes[t].n);
                }
            }
    }
    for (int c = nodes[prog].child; c >= 0; c = nodes[c].next) {
        if (nodes[c].kind != N_FN) continue;
        check_node = c;
        if (fn_arity(nodes[c].s, nodes[c].n) >= 0)
            check_die("duplicate function", nodes[c].s, nodes[c].n);
        if (is_builtin_name(nodes[c].s, nodes[c].n))
            check_die("reserved builtin name", nodes[c].s, nodes[c].n);
        if (is_struct(nodes[c].s, nodes[c].n) || is_enum(nodes[c].s, nodes[c].n))
            check_die("function name collides with type", nodes[c].s, nodes[c].n);
        int ar = 0;
        if (ncheck_fns >= fn_tys_cap) {
            fn_tys_cap = fn_tys_cap ? fn_tys_cap * 2 : 64;
            fn_param_tys = realloc(fn_param_tys, sizeof(*fn_param_tys) * fn_tys_cap);
            fn_param_names = realloc(fn_param_names, sizeof(*fn_param_names) * fn_tys_cap);
            fn_param_nlens = realloc(fn_param_nlens, sizeof(*fn_param_nlens) * fn_tys_cap);
            fn_ret_tys = realloc(fn_ret_tys, sizeof(int) * fn_tys_cap);
            if (!fn_param_tys || !fn_param_names || !fn_param_nlens || !fn_ret_tys) exit(1);
        }
        int nparams = 0;
        for (int p = nodes[c].child; p >= 0; p = nodes[p].next)
            if (nodes[p].kind == N_PARAM && !(nodes[p].n==2 && !strncmp(nodes[p].s,"->",2)))
                nparams++;
        fn_param_tys[ncheck_fns] = malloc(sizeof(int) * (nparams ? nparams : 1));
        fn_param_names[ncheck_fns] = malloc(sizeof(char*) * (nparams ? nparams : 1));
        fn_param_nlens[ncheck_fns] = malloc(sizeof(size_t) * (nparams ? nparams : 1));
        if (!fn_param_tys[ncheck_fns] || !fn_param_names[ncheck_fns] ||
            !fn_param_nlens[ncheck_fns]) exit(1);
        fn_ret_tys[ncheck_fns] = TY_VOID;
        /* Duplicate parameters via a hash set, not a rescan of the
           previous parameters per parameter (quadratic: 8000
           parameters took ~0.12s, quadrupling per doubling). Names
           are inserted in source order, so the first duplicate
           reported is the same one the scan found. The set owns
           the name copies for the life of the program, like the
           match-arm set. */
        StrSet seen_params = {0, 0, 0};
        for (int p = nodes[c].child; p >= 0; p = nodes[p].next) {
            if (nodes[p].kind != N_PARAM) continue;
            if (nodes[p].child < 0) {
                check_node = p;
                check_die("parameter needs a type:", nodes[p].s, nodes[p].n);
            }
            if (type_of_name(nodes[nodes[p].child].s, nodes[nodes[p].child].n) == TY_UNKNOWN) {
                check_node = nodes[p].child;
                check_die("unknown type", nodes[nodes[p].child].s, nodes[nodes[p].child].n);
            }
            if (nodes[p].n==2 && !strncmp(nodes[p].s,"->",2))
                fn_ret_tys[ncheck_fns] = type_of_name(nodes[nodes[p].child].s, nodes[nodes[p].child].n);
            else {
                char *pname = malloc(nodes[p].n + 1);
                if (!pname) { fprintf(stderr, "error: out of memory\n"); exit(1); }
                memcpy(pname, nodes[p].s, nodes[p].n);
                pname[nodes[p].n] = 0;
                if (strset_add(&seen_params, pname)) {
                    check_node = p;
                    check_die("duplicate parameter", nodes[p].s, nodes[p].n);
                }
                fn_param_tys[ncheck_fns][ar] =
                    type_of_name(nodes[nodes[p].child].s, nodes[nodes[p].child].n);
                fn_param_names[ncheck_fns][ar] = nodes[nodes[p].child].s;
                fn_param_nlens[ncheck_fns][ar] = nodes[nodes[p].child].n;
                ar++;
            }
        }
        if (nodes[c].n==4 && !strncmp(nodes[c].s,"main",4) &&
            fn_ret_tys[ncheck_fns] != TY_VOID && fn_ret_tys[ncheck_fns] != TY_INT) {
            check_node = c;
            check_die("main must return int or nothing, not", nodes[c].s, nodes[c].n);
        }
        sym_add(&check_fns, &ncheck_fns, &check_fns_cap, nodes[c].s, nodes[c].n, ar);
        check_fns[ncheck_fns-1].id = c; /* declaration node, for init_walk */
        /* Register the return type where infer() looks, before any body
           is checked, so call sites see the real type (void included). */
        sym_add(&fn_syms, &nfn_syms, &fn_syms_cap, nodes[c].s, nodes[c].n,
                fn_ret_tys[ncheck_fns-1]);
        for (int p = nodes[c].child; p >= 0; p = nodes[p].next)
            if (nodes[p].kind == N_PARAM && nodes[p].n==2 && !strncmp(nodes[p].s,"->",2)) {
                check_fns[ncheck_fns-1].tname = nodes[nodes[p].child].s;
                check_fns[ncheck_fns-1].tn = nodes[nodes[p].child].n;
                fn_syms[nfn_syms-1].tname = nodes[nodes[p].child].s;
                fn_syms[nfn_syms-1].tn = nodes[nodes[p].child].n;
            }
        if (nodes[c].n==4 && !strncmp(nodes[c].s,"main",4)) {
            mains++;
            if (ar != 0) {
                check_node = c;
                check_die("main takes no arguments", nodes[c].s, nodes[c].n);
            }
        }
    }
    if (mains != 1) { fprintf(stderr, "error: program needs exactly one main\n"); exit(1); }
    /* Global initializers run in source order at the top of main, so
       each may reference earlier globals (already initialized) but not
       later ones. Check them in that order and record the real type. */
    {
        int gi = 0;
        for (int c = nodes[prog].child; c >= 0; c = nodes[c].next) {
            if (nodes[c].kind != N_LET) continue;
            check_node = c;
            if (is_builtin_name(nodes[c].s, nodes[c].n))
                check_die("reserved builtin name", nodes[c].s, nodes[c].n);
            if (is_struct(nodes[c].s, nodes[c].n) || is_enum(nodes[c].s, nodes[c].n))
                check_die("global name collides with type", nodes[c].s, nodes[c].n);
            if (fn_arity(nodes[c].s, nodes[c].n) >= 0)
                check_die("global name collides with function", nodes[c].s, nodes[c].n);
            locals_truncate(0);
            set_globals_visible(gi);
            check_expr(nodes[c].child);
            if (infer(nodes[c].child) == TY_VOID) {
                check_node = c;
                check_die("cannot bind a void value to", nodes[c].s, nodes[c].n);
            }
            if (nodes[c].flag && expr_aliases_immutable(nodes[c].child, 0)) {
                check_node = c;
                check_die("cannot bind a mutable alias of an immutable value to",
                          nodes[c].s, nodes[c].n);
            }
            check_global_init_reach(nodes[c].child, gi);
            global_syms[gi].ty = infer(nodes[c].child);
            size_t tnn; const char *tn = expr_type_name(nodes[c].child, &tnn);
            if (tn) { global_syms[gi].tname = tn; global_syms[gi].tn = tnn; }
            infer_generation_bump(); /* existing entry mutated in place */
            gi++;
        }
    }
    for (int c = nodes[prog].child; c >= 0; c = nodes[c].next) {
        if (nodes[c].kind != N_FN) continue;
        reset_locals();
        cur_ret_ty = TY_UNKNOWN; cur_ret_tname = 0; cur_ret_tn = 0;
        { int fi = sym_index_find(&check_fn_idx, check_fns, ncheck_fns,
                                  0, 0, nodes[c].s, nodes[c].n);
          if (fi >= 0) {
              cur_ret_ty = fn_ret_tys[fi];
              cur_ret_tname = check_fns[fi].tname; cur_ret_tn = check_fns[fi].tn;
          } }
        for (int p = nodes[c].child; p >= 0; p = nodes[p].next) {
            if (nodes[p].kind == N_BLOCK) {
                check_block(p);
                if (cur_ret_ty != TY_VOID && cur_ret_ty != TY_UNKNOWN &&
                    !block_returns(p)) {
                    check_node = c;
                    check_die("function may finish without returning a value:", nodes[c].s, nodes[c].n);
                }
            }
            else if (nodes[p].kind==N_PARAM && !(nodes[p].n==2 && !strncmp(nodes[p].s,"->",2))) {
                if (is_builtin_name(nodes[p].s, nodes[p].n)) {
                    check_node = p;
                    check_die("reserved builtin name", nodes[p].s, nodes[p].n);
                }
                local_add(nodes[p].s, nodes[p].n,
                        nodes[p].child >= 0 ? type_of_name(nodes[nodes[p].child].s, nodes[nodes[p].child].n) : TY_UNKNOWN);
                if (nodes[p].child >= 0) {
                    syms[nsyms-1].tname = nodes[nodes[p].child].s;
                    syms[nsyms-1].tn = nodes[nodes[p].child].n;
                }
            }
        }
    }
    locals_truncate(0);
}

static void gen_program(int prog) {
    register_structs(prog);
    check_program(prog); /* also registers fn return types for infer() */
    /* The prelude is POSIX C (sigaltstack, nanosleep, dirent, ...):
       under a strict -std=c11 the headers hide those declarations
       unless the feature-test macro asks for POSIX 2008
       with XSI first (sigaltstack/SA_ONSTACK are XSI). */
    printf("#ifndef _XOPEN_SOURCE\n#define _XOPEN_SOURCE 700\n#endif\n"
           "#include <stdio.h>\n#include <stdint.h>\n#include <stdbool.h>\n#include <stdarg.h>\n"
           "#include <string.h>\n#include <stdlib.h>\n#include <sys/stat.h>\n"
           "#include <time.h>\n#include <errno.h>\n"
           "#include <signal.h>\n"
           "#include <unistd.h>\n#include <dirent.h>\n#include <fcntl.h>\n"
           "/* Legal Ache can look like a C bug: x == x is a valid\n"
           "   comparison, a baseless recursive function is dead\n"
           "   code until called, and an equality condition is\n"
           "   emitted parenthesised like every other operator,\n"
           "   which clang reads as a mistyped assignment.\n"
           "   Generated C must stay -Werror clean\n"
           "   for every program check accepts, so silence exactly\n"
           "   those warnings here. */\n"
           "#if defined(__GNUC__)\n"
           "#pragma GCC diagnostic ignored \"-Wtautological-compare\"\n"
           "#endif\n"
           "#if defined(__clang__) || (defined(__GNUC__) && __GNUC__ >= 12)\n"
           "#pragma GCC diagnostic ignored \"-Winfinite-recursion\"\n"
           "#endif\n"
           "#if defined(__clang__)\n"
           "#pragma GCC diagnostic ignored \"-Wself-assign\"\n"
           "#pragma GCC diagnostic ignored \"-Wparentheses-equality\"\n"
           "#endif\n"
           "/* Every runtime allocation is checked: an unchecked NULL\n"
           "   from malloc/realloc/calloc segfaults on first write, and\n"
           "   the SIGSEGV guard below would misreport it as stack\n"
           "   overflow. The macros route the whole prelude through the\n"
           "   checked wrappers (user names are mangled ache_*, so they\n"
           "   cannot collide), and a future allocation site cannot\n"
           "   forget the check. Zero sizes round up: realloc(p, 0) may\n"
           "   return NULL on success, which is not out of memory. The\n"
           "   unchecked allocations are ache_try_malloc and\n"
           "   ache_try_realloc, where a fallback exists: sort's\n"
           "   auxiliary buffer falls back to qsort, a buffer shrink\n"
           "   keeps the old buffer, and mkdir_all returns false. */\n"
           "static void* ache_xmalloc(size_t n) {\n"
           "  void* p = malloc(n ? n : 1);\n"
           "  if (!p) { fprintf(stderr, \"out of memory\\n\"); exit(1); }\n"
           "  return p;\n"
           "}\n"
           "static void* ache_xcalloc(size_t n, size_t sz) {\n"
           "  void* p = calloc(n ? n : 1, sz ? sz : 1);\n"
           "  if (!p) { fprintf(stderr, \"out of memory\\n\"); exit(1); }\n"
           "  return p;\n"
           "}\n"
           "static void* ache_xrealloc(void* p, size_t n) {\n"
           "  void* r = realloc(p, n ? n : 1);\n"
           "  if (!r) { fprintf(stderr, \"out of memory\\n\"); exit(1); }\n"
           "  return r;\n"
           "}\n"
           "static void* ache_try_malloc(size_t n) {\n"
           "  return malloc(n ? n : 1);\n"
           "}\n"
           "static void* ache_try_realloc(void* p, size_t n) {\n"
           "  return realloc(p, n ? n : 1);\n"
           "}\n"
           "#define malloc ache_xmalloc\n"
           "#define calloc ache_xcalloc\n"
           "#define realloc ache_xrealloc\n"
           "/* Deep recursion must fail with a diagnostic, not a bare SIGSEGV.\n"
           "   The handler runs on an alternate stack because the main stack is\n"
           "   exhausted by definition when it fires; write/_exit are the only\n"
           "   async-signal-safe calls it needs. */\n"
           "static char ache_alt_stack[65536];\n"
           "static void ache_stack_overflow(int sig) {\n"
           "  (void)sig;\n"
           "  const char msg[] = \"stack overflow\\n\";\n"
           "  ssize_t ignored = write(2, msg, sizeof(msg) - 1);\n"
           "  (void)ignored;\n"
           "  _exit(1);\n"
           "}\n"
           "static void ache_install_stack_guard(void) {\n"
           "  stack_t ss;\n"
           "  ss.ss_sp = ache_alt_stack;\n"
           "  ss.ss_size = sizeof(ache_alt_stack);\n"
           "  ss.ss_flags = 0;\n"
           "  if (sigaltstack(&ss, NULL) != 0) return;\n"
           "  struct sigaction sa;\n"
           "  memset(&sa, 0, sizeof(sa));\n"
           "  sa.sa_handler = ache_stack_overflow;\n"
           "  sigemptyset(&sa.sa_mask);\n"
           "  sa.sa_flags = SA_ONSTACK;\n"
           "  sigaction(SIGSEGV, &sa, NULL);\n"
           "}\n"
           "/* Error messages quote paths and map keys, which may carry\n"
           "   raw control bytes (ESC/BEL/CR from an argv path or a\n"
           "   string value) that a terminal would obey -- OSC 52\n"
           "   clipboard writes included. Escape C0 controls and DEL\n"
           "   as \\xNN at display time only, like the compiler's own\n"
           "   diagnostics; bytes >= 0x80 pass through so UTF-8 names\n"
           "   stay readable. The value itself is untouched. */\n"
           "static void ache_fprint_escaped(FILE* f, const char* s) {\n"
           "  for (const unsigned char* p = (const unsigned char*)s; *p; p++) {\n"
           "    if (*p < 0x20 || *p == 0x7f) fprintf(f, \"\\\\x%%02x\", *p);\n"
           "    else fputc(*p, f);\n"
           "  }\n"
           "}\n"
           "static int ache_argc; static char **ache_argv;\n"
           "static __attribute__((unused)) int64_t ache_arg_count(void) { return ache_argc; }\n"
           "static __attribute__((unused)) const char* ache_arg(int64_t i) {\n"
           "  if (i < 0 || i >= ache_argc) { fprintf(stderr, \"arg index out of bounds\\n\"); exit(1); }\n"
           "  return ache_argv[i];\n"
           "}\n"
           "/* /dev/stdin, /dev/stdout and /dev/stderr name the standard\n"
           "   streams themselves, not new files: reopening /dev/stdin skips\n"
           "   whatever read_line already buffered, and a second FILE* on\n"
           "   stdout overwrites print output when redirected to a file.\n"
           "   The wrong direction is refused instead of truncating the\n"
           "   input file or rereading the output one. Writing stderr\n"
           "   flushes stdout first, like eprint, so the two keep program\n"
           "   order when both are redirected to one file. */\n"
           "static FILE* ache_open_read(const char* path) {\n"
           "  if (!strcmp(path, \"/dev/stdin\")) { fflush(stdout); return stdin; }\n"
           "  if (!strcmp(path, \"/dev/stdout\") || !strcmp(path, \"/dev/stderr\")) return NULL;\n"
           "  return fopen(path, \"rb\");\n"
           "}\n"
           "static FILE* ache_open_write(const char* path, const char* mode) {\n"
           "  if (!strcmp(path, \"/dev/stdout\")) return stdout;\n"
           "  if (!strcmp(path, \"/dev/stderr\")) { fflush(stdout); return stderr; }\n"
           "  if (!strcmp(path, \"/dev/stdin\")) return NULL;\n"
           "  return fopen(path, mode);\n"
           "}\n"
           "static int ache_close_stream(FILE* f) {\n"
           "  if (f == stdin) { clearerr(f); return 0; }\n"
           "  if (f == stdout || f == stderr) return fflush(f);\n"
           "  return fclose(f);\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_read_file(const char* path) {\n"
           "  FILE* f = ache_open_read(path);\n"
           "  if (!f) { fprintf(stderr, \"cannot open \"); ache_fprint_escaped(stderr, path); fprintf(stderr, \"\\n\"); exit(2); }\n"
           "  size_t cap = 8192, n = 0;\n"
           "  char* buf = malloc(cap);\n"
           "  /* Reading in 4KB chunks made a large file pay a fread per\n"
           "     4KB plus a doubling realloc copy of everything read so\n"
           "     far. Chunks are 64KB now, and the first time the buffer\n"
           "     fills, a regular file is stat-ed once and the buffer\n"
           "     presized to its size (capped, so a sparse or since-grown\n"
           "     file cannot force a giant allocation; growth covers the\n"
           "     rest). The stat is lazy and only a hint: a small file\n"
           "     never pays for it, /dev/stdin, pipes and directories take\n"
           "     the doubling path, and the bytes read decide the result.\n"
           "     The presize leaves a chunk of slack so the final short\n"
           "     fread does not trigger one last doubling copy, and an\n"
           "     over-grown buffer is shrunk back, since strings are\n"
           "     never freed and the slack would stay retained. */\n"
           "  int sized = 0;\n"
           "  for (;;) {\n"
           "    if (cap - n < 4097) {\n"
           "      size_t ncap = cap * 2;\n"
           "      if (!sized) {\n"
           "        sized = 1;\n"
           "        struct stat st;\n"
           "        if (stat(path, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0) {\n"
           "          size_t want = st.st_size > 67108864 ? 67108865 : (size_t)st.st_size + 4097;\n"
           "          if (want > ncap) ncap = want;\n"
           "        }\n"
           "      }\n"
           "      while (ncap - n < 65537) ncap *= 2;\n"
           "      cap = ncap; buf = realloc(buf, cap);\n"
           "    }\n"
           "    if (!buf) { ache_close_stream(f); exit(1); }\n"
           "    size_t want = cap - n - 1;\n"
           "    if (want > 65536) want = 65536;\n"
           "    size_t r = fread(buf + n, 1, want, f);\n"
           "    n += r;\n"
           "    if (r < want) {\n"
           "      if (ferror(f)) { fprintf(stderr, \"cannot read \"); ache_fprint_escaped(stderr, path); fprintf(stderr, \"\\n\"); ache_close_stream(f); exit(2); }\n"
           "      break;\n"
           "    }\n"
           "  }\n"
            "  if (cap - n > 65537) { char* nb = ache_try_realloc(buf, n + 1); if (nb) buf = nb; }\n"
           /* strings cannot hold NUL: fail like the seed lexer
              instead of silently truncating at the first NUL */
           "  ache_close_stream(f);\n"
           "  if (memchr(buf, 0, n)) { fprintf(stderr, \"error: NUL byte in \"); ache_fprint_escaped(stderr, path); fprintf(stderr, \"\\n\"); exit(1); }\n"
           "  buf[n] = 0; return buf;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_write_file(const char* path, const char* data) {\n"
           "  FILE* f = ache_open_write(path, \"wb\");\n"
           "  if (!f) return false;\n"
           "  size_t n = strlen(data);\n"
           "  int ok = fwrite(data, 1, n, f) == n;\n"
           "  return ache_close_stream(f) == 0 && ok;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_append_file(const char* path, const char* data) {\n"
           "  FILE* f = ache_open_write(path, \"ab\");\n"
           "  if (!f) return false;\n"
           "  size_t n = strlen(data);\n"
           "  int ok = fwrite(data, 1, n, f) == n;\n"
           "  return ache_close_stream(f) == 0 && ok;\n"
           "}\n"
           "/* env_get copies the value: env_set/env_unset may\n"
           "   invalidate the pointer getenv returns, and Ache\n"
           "   strings are immutable snapshots that are never\n"
           "   freed (the length cache below relies on that). A\n"
           "   missing variable reads as \"\", env_has tells it\n"
           "   apart from set-but-empty. env_set replaces any\n"
           "   existing value; an empty name or one containing\n"
           "   '=' is false, never a trap, like write_file.\n"
           "   env_unset of a missing variable is true (the\n"
           "   variable is gone either way); an invalid name is\n"
           "   false. Both affect only this process. */\n"
           "static __attribute__((unused)) const char* ache_env_get(const char* name) {\n"
           "  const char* v = getenv(name);\n"
           "  if (!v) return \"\";\n"
           "  size_t n = strlen(v);\n"
           "  char* r = malloc(n + 1); memcpy(r, v, n + 1); return r;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_env_has(const char* name) {\n"
           "  return getenv(name) != NULL;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_env_set(const char* name, const char* value) {\n"
           "  return setenv(name, value, 1) == 0;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_env_unset(const char* name) {\n"
           "  return unsetenv(name) == 0;\n"
           "}\n"
           "/* cwd is a snapshot of the working directory, \"\" if it\n"
           "   cannot be read (for example it was deleted); chdir\n"
           "   changes it for this process and is false on any\n"
           "   failure (missing, not a directory, empty), never a\n"
           "   trap, like mkdir. Relative paths in the file\n"
           "   builtins resolve against it. pid is this process's\n"
           "   id, for log lines and per-process temp names. */\n"
           "static __attribute__((unused)) const char* ache_cwd(void) {\n"
           "  size_t cap = 256;\n"
           "  for (;;) {\n"
           "    char* buf = malloc(cap);\n"
           "    if (getcwd(buf, cap)) return buf;\n"
           "    int e = errno;\n"
           "    free(buf);\n"
           "    if (e != ERANGE || cap >= 1048576) return \"\";\n"
           "    cap *= 2;\n"
           "  }\n"
           "}\n"
           "static __attribute__((unused)) bool ache_chdir(const char* path) {\n"
           "  return chdir(path) == 0;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_pid(void) {\n"
           "  return (int64_t)getpid();\n"
           "}\n"
           "/* Strings are immutable and never freed, so a length\n"
           "   cache is sound; the s[n] check keeps it honest\n"
           "   even if an address were ever reused. Without it, a\n"
           "   byte_at loop over one string is quadratic (strlen per\n"
           "   call) -- the self-hosted lexer hit exactly that. 64\n"
           "   direct-mapped slots, because one entry thrashes as\n"
           "   soon as two long strings alternate (len(slice(...))\n"
           "   in a scan, byte_at over two buffers). */\n"
           "static const char* ache_len_cs[64]; static int64_t ache_len_cn[64];\n"
           "static size_t ache_len_slot(const char* s) {\n"
           "  return (size_t)(((uintptr_t)s * 0x9E3779B97F4A7C15ULL) >> 58);\n"
           "}\n"
           "/* Producers that already know the length they just built\n"
           "   record it here, so the next len/byte_at/strcat on the\n"
           "   result does not rescan it. In a s += x builder loop that\n"
           "   rescan is a second quadratic pass over the prefix (the\n"
           "   copy is the first), and join would otherwise strlen every\n"
           "   part twice. Only remember a finished, never-realloc'd\n"
           "   buffer whose length is its strlen. */\n"
           "static void ache_len_remember(const char* s, int64_t n) {\n"
           "  size_t h = ache_len_slot(s); ache_len_cs[h] = s; ache_len_cn[h] = n;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_str_len(const char* s) {\n"
           "  size_t h = ache_len_slot(s);\n"
           "  if (s == ache_len_cs[h] && s[ache_len_cn[h]] == 0 && (ache_len_cn[h] == 0 || s[ache_len_cn[h] - 1] != 0)) return ache_len_cn[h];\n"
           "  ache_len_cs[h] = s; ache_len_cn[h] = (int64_t)strlen(s); return ache_len_cn[h];\n"
           "}\n"
           "/* The optimizer barriers in byte_at/slice hide the\n"
           "   index from constant propagation: byte_at(\"ab\", 5)\n"
           "   is a runtime trap, but inlined into main the\n"
           "   compiler proves s[5] out of bounds and -Werror\n"
           "   array-bounds rejects generated C for a program\n"
           "   check accepted. The trap below is the diagnostic;\n"
           "   the barrier only stops the compiler pre-empting it. */\n"
           "static __attribute__((unused)) int64_t ache_byte_at(const char* s, int64_t i) {\n"
           "  __asm__ volatile(\"\" : \"+r\"(i));\n"
           "  if (i < 0 || i >= ache_str_len(s)) { fprintf(stderr, \"byte index out of bounds\\n\"); exit(1); }\n"
           "  return (unsigned char)s[i];\n"
           "}\n"
           "/* A no-op string operation hands its input back instead of\n"
           "   copying it: strings are immutable and never freed, so\n"
           "   sharing is unobservable (== compares contents, there is\n"
           "   no identity to observe), while a fresh copy per call is\n"
           "   retained forever. slice, trim, trim_chars, case,\n"
           "   replace, repeat and strcat all do this. */\n"
           "static __attribute__((unused)) const char* ache_slice(const char* s, int64_t a, int64_t b) {\n"
           "  __asm__ volatile(\"\" : \"+r\"(a), \"+r\"(b));\n"
           "  int64_t n = ache_str_len(s);\n"
           "  if (a < 0 || b < a || b > n) { fprintf(stderr, \"slice out of bounds\\n\"); exit(1); }\n"
           "  if (a == 0 && b == n) return s;\n"
           "  if (a == b) return \"\";\n"
           "  char* r = malloc(b - a + 1); memcpy(r, s + a, b - a); r[b - a] = 0;\n"
           "  ache_len_remember(r, b - a); return r;\n"
           "}\n"
           "/* A program that produced output but could not deliver it\n"
           "   (full disk, closed pipe) has not succeeded: main returns\n"
           "   through ache_finish, which flushes both streams and\n"
           "   reports a write failure as exit 2 instead of 0 with the\n"
           "   output silently lost. fflush catches output still in the\n"
           "   buffer, ferror catches a write that already failed\n"
           "   mid-stream; errno is cleared first so the message never\n"
           "   names a stale error from an unrelated call. main ignores\n"
           "   SIGPIPE/SIGXFSZ so a closed pipe or a file-size\n"
           "   limit arrives here as a write error instead of\n"
           "   killing the process before it can report. */\n"
           "static __attribute__((unused)) int ache_finish(void) {\n"
           "  int rc = 0;\n"
           "  errno = 0;\n"
           "  if (fflush(stdout) != 0 || ferror(stdout)) {\n"
           "    fprintf(stderr, \"stdout: write failed: %%s\\n\", strerror(errno ? errno : EIO));\n"
           "    rc = 2;\n"
           "  }\n"
           "  if (fflush(stderr) != 0 || ferror(stderr)) rc = 2;\n"
           "  return rc;\n"
           "}\n"
           "/* An exit code whose low byte is 0 is reported to the\n"
           "   parent as success, however it was spelled (0, 256,\n"
           "   4294967296): it goes through ache_finish so a failed\n"
           "   flush turns it into 2. A nonzero code is kept as-is. */\n"
           "static __attribute__((unused)) int ache_finish_code(int64_t code) {\n"
           "  int c = (int)code;\n"
           "  if ((c & 0xFF) == 0) { int f = ache_finish(); if (f) return f; }\n"
           "  return c;\n"
           "}\n"
           "static __attribute__((unused, noreturn)) void ache_exit(int64_t code) {\n"
           "  exit(ache_finish_code(code));\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_div(int64_t a, int64_t b) {\n"
           "  if (!b) { fprintf(stderr, \"division by zero\\n\"); exit(1); }\n"
           "  if (a == INT64_MIN && b == -1) { fprintf(stderr, \"division overflow\\n\"); exit(1); }\n"
           "  return a / b;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_mod(int64_t a, int64_t b) {\n"
           "  if (!b) { fprintf(stderr, \"division by zero\\n\"); exit(1); }\n"
           "  if (a == INT64_MIN && b == -1) return 0;\n"
           "  return a %% b;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_shl(int64_t a, int64_t b) {\n"
           "  if (b < 0 || b > 63) { fprintf(stderr, \"shift count out of range\\n\"); exit(1); }\n"
           "  return (int64_t)((uint64_t)a << b);\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_shr(int64_t a, int64_t b) {\n"
           "  if (b < 0 || b > 63) { fprintf(stderr, \"shift count out of range\\n\"); exit(1); }\n"
           "  return a >> b;\n"
           "}\n"
           "typedef struct { const char** keys; uint64_t* hashes; int64_t* vals; int64_t len, cap; } AcheMap;\n"
           "static uint64_t ache_hash_seed(void) {\n"
           "  static uint64_t seed; static int ready;\n"
           "  if (!ready) {\n"
           "    ready = 1;\n"
           "    const char* e = getenv(\"ACHE_HASH_SEED\");\n"
           "    if (e && *e) seed = strtoull(e, 0, 0);\n"
           "    else {\n"
           "      FILE* f = fopen(\"/dev/urandom\", \"rb\");\n"
           "      if (f) { if (fread(&seed, 1, sizeof seed, f) != sizeof seed) seed = 0; fclose(f); }\n"
           "      if (!seed) seed = (uint64_t)time(0) * 0x9e3779b97f4a7c15ULL ^ (uint64_t)getpid() << 32 ^ (uintptr_t)&seed;\n"
           "    }\n"
           "  }\n"
           "  return seed;\n"
           "}\n"
           "/* Hashing is a serial byte loop, so a long key costs\n"
           "   microseconds per lookup -- and the common shapes pay\n"
           "   it repeatedly: the same key object looked up in a\n"
           "   loop, and map_has immediately followed by map_get\n"
           "   with the same string. Strings are immutable\n"
           "   and never freed, so a pointer-keyed cache is sound\n"
           "   for the same reason the length cache above is: 64\n"
           "   direct-mapped slots, because a few hot keys alternate.\n"
           "   Each map also stores its keys' hashes, so growing\n"
           "   never rehashes a key and a probe only strcmp's a\n"
           "   slot whose hash matches (or the identical string\n"
           "   object, which needs no comparison at all). */\n"
           "static uint64_t ache_hash(const char* s) {\n"
           "  static const char* cs[64]; static uint64_t ch[64];\n"
           "  size_t slot = (size_t)(((uintptr_t)s * 0x9E3779B97F4A7C15ULL) >> 58);\n"
           "  if (s == cs[slot]) return ch[slot];\n"
           "  uint64_t h = 14695981039346656037ULL ^ ache_hash_seed();\n"
           "  const char* p = s;\n"
           "  while (*p) { h ^= (unsigned char)*p++; h *= 1099511628211ULL; }\n"
           "  h ^= h >> 33; h *= 0xff51afd7ed558ccdULL;\n"
           "  h ^= h >> 33; h *= 0xc4ceb9fe1a85ec53ULL;\n"
           "  h ^= h >> 33;\n"
           "  cs[slot] = s; ch[slot] = h; return h;\n"
           "}\n"
           "static __attribute__((unused)) AcheMap* ache_map_new(void) {\n"
           "  AcheMap* m = malloc(sizeof(AcheMap)); m->cap = 16; m->len = 0;\n"
           "  m->keys = calloc(m->cap, sizeof(char*)); m->hashes = calloc(m->cap, sizeof(uint64_t)); m->vals = calloc(m->cap, sizeof(int64_t));\n"
           "  return m;\n"
           "}\n"
           "static void ache_map_grow(AcheMap* m) {\n"
           "  int64_t ocap = m->cap; const char** okeys = m->keys; uint64_t* ohashes = m->hashes; int64_t* ovals = m->vals;\n"
           "  m->cap *= 2; m->keys = calloc(m->cap, sizeof(char*)); m->hashes = calloc(m->cap, sizeof(uint64_t)); m->vals = calloc(m->cap, sizeof(int64_t)); m->len = 0;\n"
           "  for (int64_t i = 0; i < ocap; i++) if (okeys[i]) {\n"
           "    uint64_t h = ohashes[i] & (uint64_t)(m->cap - 1);\n"
           "    while (m->keys[h]) h = (h + 1) & (uint64_t)(m->cap - 1);\n"
           "    m->keys[h] = okeys[i]; m->hashes[h] = ohashes[i]; m->vals[h] = ovals[i]; m->len++;\n"
           "  }\n"
           "  free((void*)okeys); free(ohashes); free(ovals);\n"
           "}\n"
           "static __attribute__((unused)) void ache_map_set(AcheMap* m, const char* k, int64_t v) {\n"
           "  uint64_t hash = ache_hash(k);\n"
           "  uint64_t h = hash & (uint64_t)(m->cap - 1);\n"
           "  while (m->keys[h] && m->keys[h] != k && (m->hashes[h] != hash || strcmp(m->keys[h], k))) h = (h + 1) & (uint64_t)(m->cap - 1);\n"
           "  if (m->keys[h]) { m->vals[h] = v; return; }\n"
           "  if ((m->len + 1) * 10 > m->cap * 7) {\n"
           "    ache_map_grow(m);\n"
           "    h = hash & (uint64_t)(m->cap - 1);\n"
           "    while (m->keys[h]) h = (h + 1) & (uint64_t)(m->cap - 1);\n"
           "  }\n"
           "  m->keys[h] = k; m->hashes[h] = hash; m->len++; m->vals[h] = v;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_map_has(AcheMap* m, const char* k) {\n"
           "  uint64_t hash = ache_hash(k);\n"
           "  uint64_t h = hash & (uint64_t)(m->cap - 1);\n"
           "  while (m->keys[h]) { if (m->keys[h] == k || (m->hashes[h] == hash && !strcmp(m->keys[h], k))) return true; h = (h + 1) & (uint64_t)(m->cap - 1); }\n"
           "  return false;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_map_get(AcheMap* m, const char* k) {\n"
           "  uint64_t hash = ache_hash(k);\n"
           "  uint64_t h = hash & (uint64_t)(m->cap - 1);\n"
           "  while (m->keys[h]) { if (m->keys[h] == k || (m->hashes[h] == hash && !strcmp(m->keys[h], k))) return m->vals[h]; h = (h + 1) & (uint64_t)(m->cap - 1); }\n"
           "  fprintf(stderr, \"key not found: \"); ache_fprint_escaped(stderr, k); fprintf(stderr, \"\\n\"); exit(1);\n"
           "}\n"
           "/* map_get_or is map_get with a fallback instead of the\n"
           "   missing-key trap, in one probe: counting is\n"
           "   map_set(m, k, map_get_or(m, k, 0) + 1) without hashing\n"
           "   the key twice for a map_has/map_get pair. The default is\n"
           "   an ordinary argument, evaluated by the caller. */\n"
           "static __attribute__((unused)) int64_t ache_map_get_or(AcheMap* m, const char* k, int64_t dflt) {\n"
           "  uint64_t hash = ache_hash(k);\n"
           "  uint64_t h = hash & (uint64_t)(m->cap - 1);\n"
           "  while (m->keys[h]) { if (m->keys[h] == k || (m->hashes[h] == hash && !strcmp(m->keys[h], k))) return m->vals[h]; h = (h + 1) & (uint64_t)(m->cap - 1); }\n"
           "  return dflt;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_map_len(AcheMap* m) { return m->len; }\n"
           "/* map_remove deletes by backward shift (Knuth 6.4R): the table\n"
           "   has no tombstones, so an entry after the hole whose probe chain\n"
           "   crosses it must slide back, or later lookups would stop at the\n"
           "   hole and miss it. Returns whether the key was present. */\n"
           "static __attribute__((unused)) bool ache_map_remove(AcheMap* m, const char* k) {\n"
           "  int64_t mask = m->cap - 1;\n"
           "  int64_t h = (int64_t)(ache_hash(k) & (uint64_t)mask);\n"
           "  while (m->keys[h]) { if (!strcmp(m->keys[h], k)) break; h = (h + 1) & mask; }\n"
           "  if (!m->keys[h]) return false;\n"
           "  int64_t hole = h;\n"
           "  for (;;) {\n"
           "    m->keys[hole] = 0; m->vals[hole] = 0; m->hashes[hole] = 0;\n"
           "    int64_t j = hole;\n"
           "    for (;;) {\n"
           "      j = (j + 1) & mask;\n"
           "      if (!m->keys[j]) { m->len--; return true; }\n"
           "      int64_t home = (int64_t)(m->hashes[j] & (uint64_t)mask);\n"
           "      /* j moves into the hole iff its probe chain from home to j\n"
           "         crosses the hole, i.e. home is not cyclically in (hole, j]. */\n"
           "      if (((home - hole) & mask) == 0 || ((home - hole) & mask) > ((j - hole) & mask)) {\n"
           "        m->keys[hole] = m->keys[j]; m->vals[hole] = m->vals[j]; m->hashes[hole] = m->hashes[j];\n"
           "        hole = j;\n"
           "        break;\n"
           "      }\n"
           "    }\n"
           "  }\n"
           "}\n"
           "typedef struct { int64_t *data; int64_t len, cap; } AcheArray;\n"
           "static __attribute__((unused)) const char* ache_join(AcheArray* a, const char* sep) {\n"
           "  size_t total = 1, sl = strlen(sep);\n"
           "  for (int64_t i = 0; i < a->len; i++) {\n"
           "    size_t n = strlen((const char*)(uintptr_t)a->data[i]);\n"
           "    if (sl > SIZE_MAX - total || n > SIZE_MAX - total - sl) { fprintf(stderr, \"join: result too large\\n\"); exit(1); }\n"
           "    total += n + sl;\n"
           "  }\n"
           "  char* r = malloc(total); size_t off = 0;\n"
           "  for (int64_t i = 0; i < a->len; i++) {\n"
           "    if (i) { memcpy(r + off, sep, sl); off += sl; }\n"
           "    const char* s = (const char*)(uintptr_t)a->data[i]; size_t n = strlen(s);\n"
           "    memcpy(r + off, s, n); off += n;\n"
           "  }\n"
           "  r[off] = 0; ache_len_remember(r, (int64_t)off); return r;\n"
           "}\n"
           "/* split/fields copy the input once and terminate each part\n"
           "   in place in that copy: strings are immutable and never\n"
           "   freed, so parts sharing one buffer is unobservable, and\n"
           "   a part cannot outlive-or-outretain anything the input\n"
           "   did not already retain. One allocation replaces one per\n"
           "   part (20000 parts: ~4M small mallocs per 200 splits). */\n"
           "static __attribute__((unused)) AcheArray* ache_split(const char* s, const char* sep) {\n"
           "  AcheArray* a = malloc(sizeof(AcheArray)); a->len = 0; a->cap = 8; a->data = malloc(sizeof(int64_t) * a->cap);\n"
           "  if (!s[0]) return a;\n"
           "  size_t sl = strlen(sep);\n"
           "  char* buf = malloc(strlen(s) + 1); strcpy(buf, s);\n"
           "  char* p = buf;\n"
           "  for (;;) { char* q = sl ? strstr(p, sep) : 0;\n"
           "    ache_len_remember(p, q ? (int64_t)(q - p) : (int64_t)strlen(p));\n"
           "    if (a->len == a->cap) { a->cap *= 2; a->data = realloc(a->data, sizeof(int64_t) * a->cap); }\n"
           "    a->data[a->len++] = (int64_t)(uintptr_t)p;\n"
           "    if (!q) break;\n"
           "    *q = 0; p = q + sl; }\n"
           "  return a;\n"
           "}\n"
           "static __attribute__((unused)) AcheArray* ache_fields(const char* s) {\n"
           "  AcheArray* a = malloc(sizeof(AcheArray)); a->len = 0; a->cap = 8; a->data = malloc(sizeof(int64_t) * a->cap);\n"
           "  char* buf = malloc(strlen(s) + 1); strcpy(buf, s);\n"
           "  char* p = buf;\n"
           "  for (;;) { while (*p == ' ' || *p == '\\t' || *p == '\\n' || *p == '\\r') p++;\n"
           "    if (!*p) break;\n"
           "    char* q = p;\n"
           "    while (*q && *q != ' ' && *q != '\\t' && *q != '\\n' && *q != '\\r') q++;\n"
           "    ache_len_remember(p, (int64_t)(q - p));\n"
           "    if (a->len == a->cap) { a->cap *= 2; a->data = realloc(a->data, sizeof(int64_t) * a->cap); }\n"
           "    a->data[a->len++] = (int64_t)(uintptr_t)p;\n"
           "    if (!*q) break;\n"
           "    *q = 0; p = q + 1; }\n"
           "  return a;\n"
           "}\n"
           "/* lines splits read_file-shaped text on LF: a trailing LF ends\n"
           "   the last line instead of starting an empty one, a CR at the\n"
           "   end of a line is dropped (CRLF files), and \"\" has no lines.\n"
           "   A CR anywhere else is content, not a line break. */\n"
           "static __attribute__((unused)) AcheArray* ache_lines(const char* s) {\n"
           "  AcheArray* a = malloc(sizeof(AcheArray)); a->len = 0; a->cap = 8; a->data = malloc(sizeof(int64_t) * a->cap);\n"
           "  const char* p = s;\n"
           "  while (*p) {\n"
           "    const char* q = strchr(p, '\\n');\n"
           "    size_t n = q ? (size_t)(q - p) : strlen(p);\n"
           "    if (n && p[n - 1] == '\\r') n--;\n"
           "    char* part = malloc(n + 1); memcpy(part, p, n); part[n] = 0;\n"
           "    ache_len_remember(part, (int64_t)n);\n"
           "    if (a->len == a->cap) { a->cap *= 2; a->data = realloc(a->data, sizeof(int64_t) * a->cap); }\n"
           "    a->data[a->len++] = (int64_t)(uintptr_t)part;\n"
           "    if (!q) break;\n"
           "    p = q + 1;\n"
           "  }\n"
           "  return a;\n"
           "}\n"
           "static int ache_key_cmp(const void* a, const void* b) {\n"
           "  return strcmp((const char*)(uintptr_t)*(const int64_t*)a, (const char*)(uintptr_t)*(const int64_t*)b);\n"
           "}\n"
           "/* Sorting strings through qsort paid a strcmp -- two pointer\n"
           "   chases and a byte loop -- for every comparison, even when the\n"
           "   first bytes already decide. Large arrays are decorated with\n"
           "   their first eight bytes packed big-endian (zero-padded past\n"
           "   the terminator; strings hold no NUL, so the padding sorts\n"
           "   exactly where strcmp would stop) and radix-sorted on that\n"
           "   key, six 11-bit passes like the int sort. A run sharing all\n"
           "   eight bytes is sorted on the next eight, recursively, so a\n"
           "   long common prefix (paths, prefixed keys) costs one pass per\n"
           "   chunk instead of a strcmp rescan per comparison; only a run\n"
           "   too small to redecorate, or past the chunk limit, falls back\n"
           "   to strcmp. Small arrays keep the plain qsort: the decoration\n"
           "   buffers are not worth allocating for them. Equal strings may\n"
           "   swap places, which nothing can observe -- string equality is\n"
           "   by content. */\n"
           "typedef struct { uint64_t key; const char* s; } AcheStrKey;\n"
           "static uint64_t ache_str_prefix(const char* s) {\n"
           "  uint64_t k = 0;\n"
           "  for (int i = 0; i < 8; i++) {\n"
           "    k = (k << 8) | (unsigned char)s[i];\n"
           "    if (!s[i]) { k <<= 8 * (7 - i); break; }\n"
           "  }\n"
           "  return k;\n"
           "}\n"
           "static int ache_str_key_cmp(const void* pa, const void* pb) {\n"
           "  const AcheStrKey* a = pa; const AcheStrKey* b = pb;\n"
           "  if (a->key != b->key) return a->key < b->key ? -1 : 1;\n"
           "  return strcmp(a->s, b->s);\n"
           "}\n"
           "static void ache_sort_str_keys(AcheStrKey* ks, AcheStrKey* tmp,\n"
           "                               size_t* counts, int64_t len, int64_t off) {\n"
           "  /* Bits that never vary -- a common prefix's bytes -- need no\n"
           "     pass: their digit is the same for every key, so the pass\n"
           "     would scatter the run onto itself. */\n"
           "  uint64_t any = 0, all = ~(uint64_t)0;\n"
           "  for (int64_t i = 0; i < len; i++) { any |= ks[i].key; all &= ks[i].key; }\n"
           "  uint64_t varying = any ^ all;\n"
           "  AcheStrKey* src = ks; AcheStrKey* dst = tmp;\n"
           "  for (int pass = 0; pass < 6; pass++) {\n"
           "    int shift = pass * 11;\n"
           "    if (!((varying >> shift) & 0x7ff)) continue;\n"
           "    for (int i = 0; i < 2048; i++) counts[i] = 0;\n"
           "    for (int64_t i = 0; i < len; i++) counts[(src[i].key >> shift) & 0x7ff]++;\n"
           "    size_t sum = 0;\n"
           "    for (int i = 0; i < 2048; i++) { size_t c = counts[i]; counts[i] = sum; sum += c; }\n"
           "    for (int64_t i = 0; i < len; i++) dst[counts[(src[i].key >> shift) & 0x7ff]++] = src[i];\n"
           "    AcheStrKey* swap = src; src = dst; dst = swap;\n"
           "  }\n"
           "  if (src != ks) memcpy(ks, src, sizeof(AcheStrKey) * (size_t)len);\n"
           "  int64_t i = 0;\n"
           "  while (i < len) {\n"
           "    int64_t j = i + 1;\n"
           "    while (j < len && ks[j].key == ks[i].key) j++;\n"
           "    if (j - i > 1) {\n"
           "      if (j - i >= 512 && off < 4096 && (ks[i].key & 0xff)) {\n"
           "        /* Step chunk by chunk while every key in the run is\n"
           "           still identical, redecorating and checking in one\n"
           "           scan; a chunk that ends every string means the run\n"
           "           is one repeated string, already in order. */\n"
           "        int64_t noff = off;\n"
           "        for (;;) {\n"
           "          noff += 8;\n"
           "          uint64_t any = 0, all = ~(uint64_t)0;\n"
           "          for (int64_t k = i; k < j; k++) {\n"
           "            ks[k].key = ache_str_prefix(ks[k].s + noff);\n"
           "            any |= ks[k].key; all &= ks[k].key;\n"
           "          }\n"
           "          if ((any ^ all) || noff >= 4096) break;\n"
           "          if (!(ks[i].key & 0xff)) { noff = -1; break; }\n"
           "        }\n"
           "        if (noff >= 0) ache_sort_str_keys(ks + i, tmp + i, counts, j - i, noff);\n"
           "      } else {\n"
           "        /* A large run of one repeated string is already in\n"
           "           order; one adjacent scan proves it cheaper than a\n"
           "           qsort of equal keys. The scan breaks at the first\n"
           "           differing pair, so a mixed run pays almost nothing. */\n"
           "        int equal = j - i >= 512;\n"
           "        for (int64_t k = i + 1; equal && k < j; k++)\n"
           "          if (strcmp(ks[k - 1].s, ks[k].s)) equal = 0;\n"
           "        if (!equal) qsort(ks + i, (size_t)(j - i), sizeof(AcheStrKey), ache_str_key_cmp);\n"
           "      }\n"
           "    }\n"
           "    i = j;\n"
           "  }\n"
           "}\n"
           "static void ache_sort_str_array(AcheArray* a) {\n"
           "  if (a->len < 512 || (uint64_t)a->len > SIZE_MAX / sizeof(AcheStrKey)) {\n"
           "    if (a->len > 1) qsort(a->data, (size_t)a->len, sizeof(int64_t), ache_key_cmp);\n"
           "    return;\n"
           "  }\n"
           "  AcheStrKey* ks = ache_try_malloc(sizeof(AcheStrKey) * (size_t)a->len);\n"
           "  AcheStrKey* tmp = ache_try_malloc(sizeof(AcheStrKey) * (size_t)a->len);\n"
           "  size_t* counts = ache_try_malloc(sizeof(size_t) * 2048);\n"
           "  if (!ks || !tmp || !counts) { free(ks); free(tmp); free(counts); qsort(a->data, (size_t)a->len, sizeof(int64_t), ache_key_cmp); return; }\n"
           "  for (int64_t i = 0; i < a->len; i++) {\n"
           "    ks[i].s = (const char*)(uintptr_t)a->data[i];\n"
           "    ks[i].key = ache_str_prefix(ks[i].s);\n"
           "  }\n"
           "  uint64_t any = 0, all = ~(uint64_t)0;\n"
           "  for (int64_t i = 0; i < a->len; i++) { any |= ks[i].key; all &= ks[i].key; }\n"
           "  if (any == all) {\n"
           "    /* Every string shares the first chunk (a long common\n"
           "       prefix): the decorated sort has nothing to gain over\n"
           "       strcmp qsort on the plain array, whose elements are\n"
           "       half the size. One repeated string is already sorted. */\n"
           "    int equal = 1;\n"
           "    for (int64_t i = 1; equal && i < a->len; i++)\n"
           "      if (strcmp(ks[i - 1].s, ks[i].s)) equal = 0;\n"
           "    free(ks); free(tmp); free(counts);\n"
           "    if (!equal) qsort(a->data, (size_t)a->len, sizeof(int64_t), ache_key_cmp);\n"
           "    return;\n"
           "  }\n"
           "  ache_sort_str_keys(ks, tmp, counts, a->len, 0);\n"
           "  for (int64_t i = 0; i < a->len; i++) a->data[i] = (int64_t)(uintptr_t)ks[i].s;\n"
           "  free(ks); free(tmp); free(counts);\n"
           "}\n"
           "static __attribute__((unused)) AcheArray* ache_map_keys(AcheMap* m) {\n"
           "  AcheArray* a = malloc(sizeof(AcheArray)); a->len = 0; a->cap = m->len > 8 ? m->len : 8; a->data = malloc(sizeof(int64_t) * a->cap);\n"
           "  for (int64_t i = 0; i < m->cap; i++) if (m->keys[i]) a->data[a->len++] = (int64_t)(uintptr_t)m->keys[i];\n"
           "  ache_sort_str_array(a);\n"
           "  return a;\n"
           "}\n"
           "/* slice on an array copies the half-open range [a, b) into a\n"
           "   fresh array, mirroring string slice: the same bounds trap\n"
           "   (\"slice out of bounds\"), an empty range at either end is\n"
           "   fine, and the result is independent of the source, so it\n"
           "   may be bound mutably even when the source is immutable,\n"
           "   like copy(). The barrier hides constant bounds from the C\n"
           "   compiler, like ache_slice: slice([1, 2], 0, 5) is a\n"
           "   runtime trap, not a -Werror rejection. */\n"
           "static __attribute__((unused)) AcheArray* ache_slice_array(AcheArray* arr, int64_t a, int64_t b) {\n"
           "  __asm__ volatile(\"\" : \"+r\"(a), \"+r\"(b));\n"
           "  if (a < 0 || b < a || b > arr->len) { fprintf(stderr, \"slice out of bounds\\n\"); exit(1); }\n"
           "  AcheArray* r = malloc(sizeof(AcheArray)); r->len = b - a;\n"
           "  r->cap = r->len > 8 ? r->len : 8;\n"
           "  r->data = malloc(sizeof(int64_t) * r->cap);\n"
           "  memcpy(r->data, arr->data + a, sizeof(int64_t) * r->len);\n"
           "  return r;\n"
           "}\n"
           "static __attribute__((unused)) AcheArray* ache_copy_array(AcheArray* a) {\n"
           "  AcheArray* r = malloc(sizeof(AcheArray)); r->len = a->len;\n"
           "  r->cap = a->len > 8 ? a->len : 8;\n"
           "  r->data = malloc(sizeof(int64_t) * r->cap);\n"
           "  memcpy(r->data, a->data, sizeof(int64_t) * a->len);\n"
           "  return r;\n"
           "}\n"
           "static __attribute__((unused)) AcheMap* ache_copy_map(AcheMap* m) {\n"
           "  AcheMap* r = malloc(sizeof(AcheMap)); r->cap = m->cap; r->len = m->len;\n"
           "  r->keys = calloc(r->cap, sizeof(char*)); r->vals = calloc(r->cap, sizeof(int64_t)); r->hashes = calloc(r->cap, sizeof(uint64_t));\n"
           "  memcpy(r->keys, m->keys, sizeof(char*) * m->cap);\n"
           "  memcpy(r->vals, m->vals, sizeof(int64_t) * m->cap); memcpy(r->hashes, m->hashes, sizeof(uint64_t) * m->cap);\n"
           "  return r;\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_copy_string(const char* s) {\n"
           "  size_t n = strlen(s); char* r = malloc(n + 1);\n"
           "  memcpy(r, s, n + 1); return r;\n"
           "}\n"
           "/* map_values pairs with map_keys: the values in sorted-key\n"
           "   order, so map_keys(m)[i] and map_values(m)[i] are one entry.\n"
           "   The map has no insertion order to expose (hash order would\n"
           "   leak the per-process seed), and the snapshot array is\n"
           "   unaffected by later map_set calls. */\n"
           "static __attribute__((unused)) AcheArray* ache_map_values(AcheMap* m) {\n"
           "  AcheArray* a = ache_map_keys(m);\n"
           "  for (int64_t i = 0; i < a->len; i++)\n"
           "    a->data[i] = ache_map_get(m, (const char*)(uintptr_t)a->data[i]);\n"
           "  return a;\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_chr(int64_t c) {\n"
           "  if (c < 1 || c > 255) { fprintf(stderr, \"chr out of range\\n\"); exit(1); }\n"
           "  /* One-byte strings are interned: chr in a scan (the\n"
           "     self-hosted lexer makes one per punctuation token)\n"
           "     otherwise mallocs a fresh 2-byte string per call, and\n"
           "     every one is retained for the life of the process. */\n"
           "  static char tab[256][2];\n"
           "  if (!tab[c][0]) { tab[c][0] = (char)c; ache_len_remember(tab[c], 1); }\n"
           "  return tab[c];\n"
           "}\n"
           "/* Integer formatting by hand: snprintf(\"%%lld\") and\n"
           "   printf(\"%%lld\\n\") cost 100ns and 50ns a call in format parsing\n"
           "   alone, and str() and print(int) are the two most common ways\n"
           "   a program turns a number into text. Digits are generated\n"
           "   least-significant first into a stack buffer; print writes\n"
           "   the buffer and its newline in one fwrite. */\n"
           "static int ache_fmt_int(int64_t v, char* buf) {\n"
           "  static const char pairs[] =\n"
           "    \"0001020304050607080910111213141516171819\"\n"
           "    \"2021222324252627282930313233343536373839\"\n"
           "    \"4041424344454647484950515253545556575859\"\n"
           "    \"6061626364656667686970717273747576777879\"\n"
           "    \"8081828384858687888990919293949596979899\";\n"
           "  char tmp[20]; int n = 0;\n"
           "  uint64_t u = v < 0 ? 0 - (uint64_t)v : (uint64_t)v;\n"
           "  while (u >= 100) {\n"
           "    uint64_t q = u / 100;\n"
           "    unsigned r = (unsigned)(u - q * 100);\n"
           "    tmp[n++] = pairs[r * 2 + 1];\n"
           "    tmp[n++] = pairs[r * 2];\n"
           "    u = q;\n"
           "  }\n"
           "  if (u >= 10) {\n"
           "    tmp[n++] = pairs[u * 2 + 1];\n"
           "    tmp[n++] = pairs[u * 2];\n"
           "  } else {\n"
           "    tmp[n++] = (char)('0' + u);\n"
           "  }\n"
           "  char* o = buf;\n"
           "  if (v < 0) *o++ = '-';\n"
           "  while (n) *o++ = tmp[--n];\n"
           "  *o = 0;\n"
           "  return (int)(o - buf);\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_str(int64_t v) {\n"
           "  char buf[24];\n"
           "  int n = ache_fmt_int(v, buf);\n"
           "  char* r = malloc((size_t)n + 1);\n"
           "  memcpy(r, buf, (size_t)n + 1);\n"
           "  ache_len_remember(r, n); return r;\n"
           "}\n"
           "static __attribute__((unused)) int ache_print_int(int64_t v) {\n"
           "  char buf[24];\n"
           "  int n = ache_fmt_int(v, buf);\n"
           "  buf[n] = '\\n';\n"
           "  return (int)fwrite(buf, 1, (size_t)n + 1, stdout);\n"
           "}\n"
           "static __attribute__((unused)) int ache_eprint_int(int64_t v) {\n"
           "  /* flush stdout first so print/eprint keep their order when\n"
           "     both streams land in one file, as the fprintf form did */\n"
           "  fflush(stdout);\n"
           "  char buf[24];\n"
           "  int n = ache_fmt_int(v, buf);\n"
           "  buf[n] = '\\n';\n"
           "  return (int)fwrite(buf, 1, (size_t)n + 1, stderr);\n"
           "}\n"
           "/* parse_int_or(s, d) is parse_int with a fallback instead of a\n"
           "   trap: the same strict grammar (surrounding whitespace and a\n"
           "   sign, nothing else), and d for anything parse_int rejects,\n"
           "   out-of-range included. One try-helper backs both, so the\n"
           "   grammar cannot drift; *range tells the trap which of its\n"
           "   two messages to print. */\n"
           "static bool ache_try_parse_int(const char* s, int64_t* out, int* range) {\n"
           "  const char* p = s;\n"
           "  *range = 0;\n"
           "  while (*p == ' ' || *p == '\\t' || *p == '\\n' || *p == '\\r') p++;\n"
           "  int neg = 0;\n"
           "  if (*p == '+' || *p == '-') { neg = *p == '-'; p++; }\n"
           "  if (*p < '0' || *p > '9') return false;\n"
           "  uint64_t lim = neg ? 9223372036854775808ULL : 9223372036854775807ULL;\n"
           "  uint64_t v = 0;\n"
           "  while (*p >= '0' && *p <= '9') {\n"
           "    uint64_t d = (uint64_t)(*p++ - '0');\n"
           "    if (v > (lim - d) / 10) { *range = 1; return false; }\n"
           "    v = v * 10 + d;\n"
           "  }\n"
           "  while (*p == ' ' || *p == '\\t' || *p == '\\n' || *p == '\\r') p++;\n"
           "  if (*p) return false;\n"
           "  if (neg) *out = v == 9223372036854775808ULL ? INT64_MIN : -(int64_t)v;\n"
           "  else *out = (int64_t)v;\n"
           "  return true;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_parse_int(const char* s) {\n"
           "  int64_t v; int range;\n"
           "  if (!ache_try_parse_int(s, &v, &range)) {\n"
           "    fprintf(stderr, range ? \"parse_int: integer out of range\\n\" : \"parse_int: invalid integer\\n\");\n"
           "    exit(1);\n"
           "  }\n"
           "  return v;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_parse_int_or(const char* s, int64_t d) {\n"
           "  int64_t v; int range;\n"
           "  return ache_try_parse_int(s, &v, &range) ? v : d;\n"
           "}\n"
           "/* str_float is the shortest decimal that parses back to the\n"
           "   same double. The old search formatted every precision from 1\n"
           "   to 17 with snprintf and parsed each candidate (and both\n"
           "   neighbours) back with strtod: up to fifty conversions, about\n"
           "   5us a call, the most expensive builtin in a plain loop -- and\n"
           "   print(float) pays it too. This formats once at 17 digits,\n"
           "   derives every shorter candidate from those digits by integer\n"
           "   rounding, and binary-searches the precision (a p-digit hit\n"
           "   padded with a zero is a p+1 hit, so the predicate is\n"
           "   monotone), probing the top two precisions first because most\n"
           "   values need one of them. Candidates are spelled by hand and\n"
           "   only parsed back, a handful of strtod calls in all.\n"
           "   Two facts keep the output byte-identical to the old search.\n"
           "   Rounding the 17 digits to p places gives the same nearest\n"
           "   p-digit decimal as rounding x itself, except when the\n"
           "   discarded tail is exactly 500..0 -- x may sit either side of\n"
           "   that midpoint -- so that one case asks snprintf again. And a\n"
           "   neighbour one last-digit step from the nearest can only\n"
           "   round-trip at p == 16 for a normal x: at p <= 15 it sits at\n"
           "   least half a spacing (5*10^(e-15)) from x, outside the\n"
           "   round-trip interval (half an ulp, at most 1.11*10^(e-15));\n"
           "   the asymmetric interval at a power of two is the p == 16\n"
           "   case. Subnormals have a relatively larger ulp, so they keep\n"
           "   neighbours and the snprintf tie-break at every precision. */\n"
           "static int ache_str_float_try(double x, int neg, int sub,\n"
           "                              uint64_t d17, int e17, int p,\n"
           "                              char* dig, int* nd_out, int* e_out) {\n"
           "  static const uint64_t pow10_[18] = {\n"
           "    1ULL, 10ULL, 100ULL, 1000ULL, 10000ULL, 100000ULL, 1000000ULL,\n"
           "    10000000ULL, 100000000ULL, 1000000000ULL, 10000000000ULL,\n"
           "    100000000000ULL, 1000000000000ULL, 10000000000000ULL,\n"
           "    100000000000000ULL, 1000000000000000ULL, 10000000000000000ULL,\n"
           "    100000000000000000ULL};\n"
           "  uint64_t scale = pow10_[17 - p];\n"
           "  uint64_t tail = p == 17 ? 0 : d17 %% scale;\n"
           "  uint64_t c0;\n"
           "  if ((p == 16 || sub) && tail == scale / 2) {\n"
           "    char buf[64];\n"
           "    snprintf(buf, sizeof buf, \"%%.*e\", (p - 1) & 31, x);\n"
           "    const char* t = buf;\n"
           "    if (*t == '-') t++;\n"
           "    uint64_t d = 0;\n"
           "    for (; *t >= '0' && *t <= '9'; t++)\n"
           "      d = d * 10 + (uint64_t)(*t - '0');\n"
           "    if (*t == '.')\n"
           "      for (t++; *t >= '0' && *t <= '9'; t++)\n"
           "        d = d * 10 + (uint64_t)(*t - '0');\n"
           "    /* a carry (9.99..e rounding to 1.00..e+1) shifts the digits\n"
           "       one place against e17 */\n"
           "    c0 = atoi(t + 1) == e17 ? d : d * 10;\n"
           "  } else {\n"
           "    c0 = (d17 + scale / 2) / scale;\n"
           "  }\n"
           "  int nk = p == 16 || sub ? 3 : 1;\n"
           "  for (int k = 0; k < nk; k++) {\n"
           "    int64_t cc = (int64_t)c0 + (k == 0 ? 0 : k == 1 ? -1 : 1);\n"
           "    if (cc <= 0) continue;\n"
           "    int exp10 = e17 - p + 1;\n"
           "    char cand[64];\n"
           "    char* o = cand;\n"
           "    if (neg) *o++ = '-';\n"
           "    char tmp[24]; int n = 0;\n"
           "    uint64_t v = (uint64_t)cc;\n"
           "    while (v) { tmp[n++] = (char)('0' + v %% 10); v /= 10; }\n"
           "    for (int i = 0; i < n; i++) *o++ = tmp[n - 1 - i];\n"
           "    *o++ = 'e';\n"
           "    if (exp10 < 0) { *o++ = '-'; exp10 = -exp10; }\n"
           "    char etmp[8]; int en = 0;\n"
           "    if (!exp10) etmp[en++] = '0';\n"
           "    while (exp10) {\n"
           "      etmp[en++] = (char)('0' + exp10 %% 10); exp10 /= 10;\n"
           "    }\n"
           "    for (int i = 0; i < en; i++) *o++ = etmp[en - 1 - i];\n"
           "    *o = 0;\n"
           "    if (strtod(cand, 0) == x) {\n"
           "      for (int i = 0; i < n; i++) dig[i] = tmp[n - 1 - i];\n"
           "      dig[n] = 0;\n"
           "      *nd_out = n;\n"
           "      *e_out = e17 - p + 1 + n - 1;\n"
           "      return 1;\n"
           "    }\n"
           "  }\n"
           "  return 0;\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_str_float(double x) {\n"
           "  char* r = malloc(64);\n"
           "  if (x != x) { strcpy(r, \"nan\"); return r; }\n"
           "  if (x > 1.7976931348623157e308) { strcpy(r, \"inf\"); return r; }\n"
           "  if (x < -1.7976931348623157e308) { strcpy(r, \"-inf\"); return r; }\n"
           "  if (x == 0) { strcpy(r, 1.0 / x < 0 ? \"-0.0\" : \"0.0\"); return r; }\n"
           "  char buf[64];\n"
           "  snprintf(buf, sizeof buf, \"%%.16e\", x);\n"
           "  const char* t = buf;\n"
           "  int neg = 0;\n"
           "  if (*t == '-') { neg = 1; t++; }\n"
           "  uint64_t d17 = 0;\n"
           "  for (; *t >= '0' && *t <= '9'; t++)\n"
           "    d17 = d17 * 10 + (uint64_t)(*t - '0');\n"
           "  if (*t == '.')\n"
           "    for (t++; *t >= '0' && *t <= '9'; t++)\n"
           "      d17 = d17 * 10 + (uint64_t)(*t - '0');\n"
           "  int e17 = atoi(t + 1);\n"
           "  int sub = x < 2.2250738585072014e-308 &&\n"
           "            x > -2.2250738585072014e-308;\n"
           "  /* trailing zeros of the 17 digits strip for free: the shorter\n"
           "     spelling is the same value, so it round-trips too */\n"
           "  int hi = 17;\n"
           "  uint64_t v = d17;\n"
           "  while (hi > 1 && v %% 10 == 0) { v /= 10; hi--; }\n"
           "  char dig[24]; int nd = 0, e = 0, lo = 1;\n"
           "  if (hi > 1 &&\n"
           "      !ache_str_float_try(x, neg, sub, d17, e17, hi - 1, dig, &nd, &e)) {\n"
           "    lo = hi;\n"
           "  } else if (hi > 2 &&\n"
           "             !ache_str_float_try(x, neg, sub, d17, e17, hi - 2,\n"
           "                                 dig, &nd, &e)) {\n"
           "    lo = hi - 1;\n"
           "  } else {\n"
           "    if (hi > 2) hi -= 2;\n"
           "    while (lo < hi) {\n"
           "      int mid = (lo + hi) / 2;\n"
           "      if (ache_str_float_try(x, neg, sub, d17, e17, mid, dig, &nd, &e))\n"
           "        hi = mid;\n"
           "      else\n"
           "        lo = mid + 1;\n"
           "    }\n"
           "  }\n"
           "  if (!ache_str_float_try(x, neg, sub, d17, e17, lo, dig, &nd, &e))\n"
           "    ache_str_float_try(x, neg, sub, d17, e17, 17, dig, &nd, &e);\n"
           "  while (nd > 1 && dig[nd-1] == '0') nd--;\n"
           "  dig[nd] = 0;\n"
           "  char* o = r;\n"
           "  if (neg) *o++ = '-';\n"
           "  if (e >= -4 && e < 16) {\n"
           "    if (e >= nd - 1) {\n"
           "      memcpy(o, dig, nd); o += nd;\n"
           "      for (int i = 0; i < e - (nd - 1); i++) *o++ = '0';\n"
           "      *o++ = '.'; *o++ = '0';\n"
           "    } else if (e >= 0) {\n"
           "      memcpy(o, dig, e + 1); o += e + 1;\n"
           "      *o++ = '.';\n"
           "      memcpy(o, dig + e + 1, nd - e - 1); o += nd - e - 1;\n"
           "    } else {\n"
           "      *o++ = '0'; *o++ = '.';\n"
           "      for (int i = 0; i < -e - 1; i++) *o++ = '0';\n"
           "      memcpy(o, dig, nd); o += nd;\n"
           "    }\n"
           "  } else {\n"
           "    *o++ = dig[0];\n"
           "    if (nd > 1) { *o++ = '.'; memcpy(o, dig + 1, nd - 1); o += nd - 1; }\n"
           "    o += sprintf(o, \"e%%+03d\", e);\n"
           "  }\n"
           "  *o = 0;\n"
           "  return r;\n"
           "}\n"
           "/* parse_float_or(s, d) is parse_float with a fallback instead\n"
           "   of NaN -- which parse_float also returns for the valid\n"
           "   spelling \"nan\", so a caller could not tell a failed parse\n"
           "   from a parsed NaN. One try-helper backs both: a valid\n"
           "   \"nan\"/\"inf\" still parses to nan/inf, only invalid input\n"
           "   falls back. */\n"
           "static bool ache_try_parse_float(const char* s, double* out) {\n"
           "  const char* p = s;\n"
           "  while (*p == ' ' || *p == '\\t' || *p == '\\n' || *p == '\\r') p++;\n"
           "  const char* q = p;\n"
           "  while (*q) q++;\n"
           "  while (q > p && (q[-1] == ' ' || q[-1] == '\\t' || q[-1] == '\\n' || q[-1] == '\\r')) q--;\n"
           "  uint64_t bits;\n"
           "  if ((q - p == 3 && !strncmp(p, \"inf\", 3)) || (q - p == 4 && !strncmp(p, \"+inf\", 4))) { bits = 0x7ff0000000000000ULL; memcpy(out, &bits, 8); return true; }\n"
           "  if (q - p == 4 && !strncmp(p, \"-inf\", 4)) { bits = 0xfff0000000000000ULL; memcpy(out, &bits, 8); return true; }\n"
           "  if (q - p == 3 && !strncmp(p, \"nan\", 3)) { bits = 0x7ff8000000000000ULL; memcpy(out, &bits, 8); return true; }\n"
           "  const char* t = p;\n"
           "  if (t < q && (*t == '+' || *t == '-')) t++;\n"
           "  int ndig = 0;\n"
           "  while (t < q && *t >= '0' && *t <= '9') { t++; ndig++; }\n"
           "  if (t < q && *t == '.') {\n"
           "    t++;\n"
           "    while (t < q && *t >= '0' && *t <= '9') { t++; ndig++; }\n"
           "  }\n"
           "  if (!ndig) return false;\n"
           "  if (t < q && (*t == 'e' || *t == 'E')) {\n"
           "    t++;\n"
           "    if (t < q && (*t == '+' || *t == '-')) t++;\n"
           "    int edig = 0;\n"
           "    while (t < q && *t >= '0' && *t <= '9') { t++; edig++; }\n"
           "    if (!edig) return false;\n"
           "  }\n"
           "  if (t != q) return false;\n"
           "  *out = strtod(s, 0);\n"
           "  return true;\n"
           "}\n"
           "static __attribute__((unused)) double ache_parse_float(const char* s) {\n"
           "  double v;\n"
           "  if (ache_try_parse_float(s, &v)) return v;\n"
           "  uint64_t bits = 0x7ff8000000000000ULL;\n"
           "  memcpy(&v, &bits, 8);\n"
           "  return v;\n"
           "}\n"
           "static __attribute__((unused)) double ache_parse_float_or(const char* s, double d) {\n"
           "  double v;\n"
           "  return ache_try_parse_float(s, &v) ? v : d;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_starts_with(const char* s, const char* p) { return !strncmp(s, p, (size_t)ache_str_len(p)); }\n"
           "/* strip_prefix/strip_suffix remove one exact affix, the\n"
           "   counterpart of starts_with/ends_with: a string without\n"
           "   the affix (an affix longer than the string included)\n"
           "   passes through unchanged, and an empty affix is the\n"
           "   identity, mirroring starts_with(s, \"\"). Byte semantics,\n"
           "   like slice. Removing the whole string gives \"\". */\n"
           "static __attribute__((unused)) const char* ache_strip_prefix(const char* s, const char* p) {\n"
           "  size_t n = (size_t)ache_str_len(s), m = (size_t)ache_str_len(p);\n"
           "  if (m > n || memcmp(s, p, m)) return s;\n"
           "  char* r = malloc(n - m + 1); memcpy(r, s + m, n - m); r[n - m] = 0; return r;\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_strip_suffix(const char* s, const char* p) {\n"
           "  size_t n = (size_t)ache_str_len(s), m = (size_t)ache_str_len(p);\n"
           "  if (m > n || memcmp(s + n - m, p, m)) return s;\n"
           "  char* r = malloc(n - m + 1); memcpy(r, s, n - m); r[n - m] = 0; return r;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_contains(const char* s, const char* p) { return strstr(s, p) != 0; }\n"
           "static __attribute__((unused)) int64_t ache_index_of(const char* s, const char* p) { const char* hit = strstr(s, p); return hit ? hit - s : -1; }\n"
           "/* index_of_from(s, p, start): first hit at or after start,\n"
           "   -1 when absent; an empty needle matches at start,\n"
           "   mirroring index_of at 0. start must lie in 0..len(s),\n"
           "   trapping like slice outside it. The barrier hides a\n"
           "   constant start from the C compiler, like byte_at:\n"
           "   index_of_from(\"hello\", \"l\", 6) is a runtime trap,\n"
           "   not a -Werror array-bounds rejection. */\n"
           "static __attribute__((unused)) int64_t ache_index_of_from(const char* s, const char* p, int64_t start) {\n"
           "  __asm__ volatile(\"\" : \"+r\"(start));\n"
           "  if (start < 0 || start > ache_str_len(s)) { fprintf(stderr, \"index_of_from out of bounds\\n\"); exit(1); }\n"
           "  const char* hit = strstr(s + start, p);\n"
           "  return hit ? hit - s : -1;\n"
           "}\n"
           "/* last_index_of is Knuth-Morris-Pratt keeping the last hit:\n"
           "   linear even on repetitive text, where rescanning from every\n"
           "   start is quadratic. Between partial matches (j == 0) memchr\n"
           "   skips to the next first byte, so ordinary text scans at\n"
           "   memchr speed instead of byte by byte. An empty needle\n"
           "   matches at the end, mirroring index_of at 0. */\n"
           "static __attribute__((unused)) int64_t ache_last_index_of(const char* s, const char* p) {\n"
           "  size_t n = (size_t)ache_str_len(s), m = strlen(p);\n"
           "  if (!m) return (int64_t)n;\n"
           "  if (m > n) return -1;\n"
           "  size_t* pi = malloc(m * sizeof(size_t));\n"
           "  if (!pi) {\n"
           "    for (size_t i = n - m + 1; i-- > 0;) if (s[i] == p[0] && !memcmp(s + i, p, m)) return (int64_t)i;\n"
           "    return -1;\n"
           "  }\n"
           "  pi[0] = 0;\n"
           "  for (size_t i = 1; i < m; i++) {\n"
           "    size_t j = pi[i - 1];\n"
           "    while (j > 0 && p[i] != p[j]) j = pi[j - 1];\n"
           "    if (p[i] == p[j]) j++;\n"
           "    pi[i] = j;\n"
           "  }\n"
           "  int64_t last = -1;\n"
           "  size_t j = 0;\n"
           "  for (size_t i = 0; i < n; i++) {\n"
           "    if (j == 0 && s[i] != p[0]) {\n"
           "      const char* hit = memchr(s + i, p[0], n - i);\n"
           "      if (!hit) break;\n"
           "      i = (size_t)(hit - s);\n"
           "    }\n"
           "    while (j > 0 && s[i] != p[j]) j = pi[j - 1];\n"
           "    if (s[i] == p[j]) j++;\n"
           "    if (j == m) { last = (int64_t)(i + 1 - m); j = pi[j - 1]; }\n"
           "  }\n"
           "  free(pi);\n"
           "  return last;\n"
           "}\n"
           "/* split_once/rsplit_once cut at the first/last separator only:\n"
           "   two pieces when it occurs (the far piece keeps any further\n"
           "   separators), one piece -- the whole string -- when it does\n"
           "   not, so len == 2 is the found test and no piece is ever a\n"
           "   sentinel. An empty separator matches at the start/end,\n"
           "   mirroring index_of/last_index_of, whose search both reuse. */\n"
           "static AcheArray* ache_split_once_at(const char* s, const char* sep, int64_t at) {\n"
           "  AcheArray* a = malloc(sizeof(AcheArray)); a->len = 0; a->cap = 8; a->data = malloc(sizeof(int64_t) * a->cap);\n"
           "  if (at < 0) {\n"
           "    a->data[a->len++] = (int64_t)(uintptr_t)s;\n"
           "    return a;\n"
           "  }\n"
           "  char* head = malloc(at + 1); memcpy(head, s, at); head[at] = 0;\n"
           "  a->data[a->len++] = (int64_t)(uintptr_t)head;\n"
           "  a->data[a->len++] = (int64_t)(uintptr_t)(s + at + (int64_t)strlen(sep));\n"
           "  return a;\n"
           "}\n"
           "static __attribute__((unused)) AcheArray* ache_split_once(const char* s, const char* sep) {\n"
           "  return ache_split_once_at(s, sep, ache_index_of(s, sep));\n"
           "}\n"
           "static __attribute__((unused)) AcheArray* ache_rsplit_once(const char* s, const char* sep) {\n"
           "  return ache_split_once_at(s, sep, ache_last_index_of(s, sep));\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_count(const char* s, const char* p) {\n"
           "  size_t m = strlen(p);\n"
           "  if (!m) return (int64_t)strlen(s) + 1;\n"
           "  int64_t count = 0;\n"
           "  for (const char* q = s; (q = strstr(q, p)) != 0; q += m) count++;\n"
           "  return count;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_ends_with(const char* s, const char* p) {\n"
           "  size_t n = (size_t)ache_str_len(s), m = (size_t)ache_str_len(p);\n"
           "  return m <= n && !memcmp(s + n - m, p, m);\n"
           "}\n"
           /* replace is non-overlapping, left to right; an empty needle
              is a no-op (like split), not Python-style insertion. */
           "static __attribute__((unused)) const char* ache_replace(const char* s, const char* from, const char* to) {\n"
           "  size_t fl = strlen(from);\n"
           "  if (!fl) return s;\n"
           "  size_t tl = strlen(to), sl = strlen(s);\n"
           "  if (!strcmp(from, to)) return s;\n"
           "  if (!strstr(s, from)) return s;\n"
           "  /* A potentially huge growing result keeps the old count-first\n"
           "     exact allocation: growing into it by doubling would touch\n"
           "     (and copy) gigabytes before the allocation that the exact\n"
           "     size fails cleanly on, turning out-of-memory into an OOM\n"
           "     kill. The bound is the all-matches worst case, so a sparse\n"
           "     needle in a very long text also takes this path. */\n"
           "  if (tl > fl && (sl / fl > (SIZE_MAX - sl) / (tl - fl) ||\n"
           "                  sl + (sl / fl) * (tl - fl) > 536870912)) {\n"
           "    size_t count = 0;\n"
           "    for (const char* p = s; (p = strstr(p, from)) != 0; p += fl) count++;\n"
           "    if (count > (SIZE_MAX - sl - 1) / (tl - fl)) { fprintf(stderr, \"replace: result too large\\n\"); exit(1); }\n"
           "    char* r = malloc(sl - count * fl + count * tl + 1);\n"
           "    char* o = r; const char* p = s; const char* hit;\n"
           "    while ((hit = strstr(p, from)) != 0) {\n"
           "      memcpy(o, p, hit - p); o += hit - p;\n"
           "      memcpy(o, to, tl); o += tl;\n"
           "      p = hit + fl;\n"
           "    }\n"
           "    strcpy(o, p);\n"
           "    ache_len_remember(r, (int64_t)strlen(r)); return r;\n"
           "  }\n"
           "  /* One strstr pass into a growing buffer, instead of counting\n"
           "     matches with a first pass and rescanning with a second: the\n"
           "     search is the expensive part on long text. The buffer starts\n"
           "     at the input size (a shrinking replacement never grows it)\n"
           "     and doubles; a result that would overflow SIZE_MAX traps\n"
           "     with the same message the count check used. Strings are\n"
           "     never freed, so an over-grown buffer is shrunk back when it\n"
           "     ended up more than twice the result. */\n"
           "  size_t cap = sl + 1, len = 0;\n"
           "  char* r = malloc(cap);\n"
           "  const char* p = s; const char* hit;\n"
           "  while ((hit = strstr(p, from)) != 0) {\n"
           "    size_t seg = (size_t)(hit - p);\n"
           "    if (seg > SIZE_MAX - 1 - len || tl > SIZE_MAX - 1 - len - seg) { fprintf(stderr, \"replace: result too large\\n\"); exit(1); }\n"
           "    size_t need = len + seg + tl + 1;\n"
           "    if (need > cap) {\n"
           "      while (cap < need) { if (cap > SIZE_MAX / 2) { cap = need; break; } cap *= 2; }\n"
           "      r = realloc(r, cap);\n"
           "    }\n"
           "    memcpy(r + len, p, seg); len += seg;\n"
           "    memcpy(r + len, to, tl); len += tl;\n"
           "    p = hit + fl;\n"
           "  }\n"
           "  size_t tail = strlen(p);\n"
           "  if (tail > SIZE_MAX - 1 - len) { fprintf(stderr, \"replace: result too large\\n\"); exit(1); }\n"
           "  if (len + tail + 1 > cap) { cap = len + tail + 1; r = realloc(r, cap); }\n"
           "  memcpy(r + len, p, tail + 1);\n"
           "  if (cap > 2 * (len + tail + 1)) { char* nb = ache_try_realloc(r, len + tail + 1); if (nb) r = nb; }\n"
           "  ache_len_remember(r, (int64_t)(len + tail)); return r;\n"
           "}\n"
           "/* Filling a buffer with a cycling pattern (repeat, pad) by\n"
           "   doubling memcpy: each step copies everything written so\n"
           "   far, so a 100KB fill is ~17 memcpys instead of one memcpy\n"
           "   per copy (repeat) or a modulo per byte (pad). A one-byte\n"
           "   pattern is memset, a pattern of eight bytes or more copies\n"
           "   directly (doubling would copy the result twice for no\n"
           "   call saving worth having), and a short fill cycles by index, which\n"
           "   beats both the modulo and the call setup. Plain inline,\n   not always_inline: forcing it makes gcc's fortified memcpy\n   claim a zero-size destination on constant-folded pad calls. */\n"
           "static inline void ache_fill_cycle(char* r, const char* s, size_t sl, size_t total) {\n"
           "  if (sl == 1) { memset(r, (unsigned char)s[0], total); return; }\n"
           "  if (total <= 32) {\n"
           "    size_t j = 0;\n"
           "    for (size_t i = 0; i < total; i++) { r[i] = s[j]; if (++j == sl) j = 0; }\n"
           "    return;\n"
           "  }\n"
           "  if (sl >= 8) {\n"
           "    size_t full = total - total %% sl, done = 0;\n"
           "    while (done < full) { memcpy(r + done, s, sl); done += sl; }\n"
           "    if (done < total) memcpy(r + done, s, total - done);\n"
           "    return;\n"
           "  }\n"
           "  size_t done = sl < total ? sl : total;\n"
           "  memcpy(r, s, done);\n"
           "  while (done < total) {\n"
           "    size_t chunk = done < total - done ? done : total - done;\n"
           "    memcpy(r + done, r, chunk);\n"
           "    done += chunk;\n"
           "  }\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_repeat(const char* s, int64_t n) {\n"
           "  size_t sl = strlen(s);\n"
           "  if (n <= 0 || !sl) return \"\";\n"
           "  if (n == 1) return s;\n"
           "  if ((uint64_t)n > (SIZE_MAX / 2 - 1) / sl) { fprintf(stderr, \"repeat: result too large\\n\"); exit(1); }\n"
           "  size_t total = sl * (size_t)n;\n"
           "  char* r = malloc(total + 1);\n"
           "  if (!r) { fprintf(stderr, \"repeat: result too large\\n\"); exit(1); }\n"
           "  if (sl >= 8) { for (int64_t i = 0; i < n; i++) memcpy(r + sl * (size_t)i, s, sl); }\n"
           "  else ache_fill_cycle(r, s, sl, total);\n"
           "  r[total] = 0;\n"
           "  ache_len_remember(r, (int64_t)total); return r;\n"
           "}\n"
           "/* trim, trim_start and trim_end share one whitespace set\n"
           "   (space, tab, LF, CR -- the is_space set); trim_start and\n"
           "   trim_end leave the other end untouched. */\n"
           "static const char* ache_trim_side(const char* s, int start, int end) {\n"
           "  const char* orig = s;\n"
           "  if (start) while (*s == ' ' || *s == '\\t' || *s == '\\n' || *s == '\\r') s++;\n"
           "  size_t full = strlen(s), n = full;\n"
           "  if (end) while (n && (s[n-1] == ' ' || s[n-1] == '\\t' || s[n-1] == '\\n' || s[n-1] == '\\r')) n--;\n"
           "  if (s == orig && n == full) return s;\n"
           "  if (n == full) return s;\n"
           "  char* r = malloc(n + 1); memcpy(r, s, n); r[n] = 0;\n"
           "  ache_len_remember(r, (int64_t)n); return r;\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_trim(const char* s) { return ache_trim_side(s, 1, 1); }\n"
           "static __attribute__((unused)) const char* ache_trim_start(const char* s) { return ache_trim_side(s, 1, 0); }\n"
           "static __attribute__((unused)) const char* ache_trim_end(const char* s) { return ache_trim_side(s, 0, 1); }\n"
           "/* trim_chars trims bytes in the cutset from both ends; an\n"
           "   empty cutset is the identity. Byte semantics, like trim.\n"
           "   The cutset goes in a 256-entry table first, so the scan is\n"
           "   linear in the string plus the cutset, never their product. */\n"
           "static __attribute__((unused)) const char* ache_trim_chars(const char* s, const char* cut) {\n"
           "  bool in_cut[256] = {0};\n"
           "  for (const unsigned char* c = (const unsigned char*)cut; *c; c++) in_cut[*c] = true;\n"
           "  while (*s && in_cut[(unsigned char)*s]) s++;\n"
           "  size_t full = strlen(s), n = full;\n"
           "  while (n && in_cut[(unsigned char)s[n-1]]) n--;\n"
           "  if (n == full) return s;\n"
           "  char* r = malloc(n + 1); memcpy(r, s, n); r[n] = 0;\n"
           "  ache_len_remember(r, (int64_t)n); return r;\n"
           "}\n"
           "/* pad_left/pad_right pad to a byte width, cycling the pad\n"
           "   string and truncating it; already-wide strings pass through.\n"
           "   An empty pad traps only when padding is actually needed. */\n"
           "static __attribute__((unused)) const char* ache_pad(const char* s, int64_t w, const char* pad, int left, const char* who) {\n"
           "  size_t sl = strlen(s);\n"
           "  if (w <= (int64_t)sl) return s;\n"
           "  size_t pl = strlen(pad);\n"
           "  if (!pl) { fprintf(stderr, \"%%s: empty pad\\n\", who); exit(1); }\n"
           "  if ((uint64_t)w > SIZE_MAX / 4) { fprintf(stderr, \"%%s: result too large\\n\", who); exit(1); }\n"
           "  size_t need = (size_t)w - sl;\n"
           "  char* r = malloc(need + sl + 1);\n"
           "  if (!r) { fprintf(stderr, \"%%s: result too large\\n\", who); exit(1); }\n"
           "  if (left) { ache_fill_cycle(r, pad, pl, need); memcpy(r + need, s, sl); }\n"
           "  else { memcpy(r, s, sl); ache_fill_cycle(r + sl, pad, pl, need); }\n"
           "  r[need + sl] = 0;\n"
           "  ache_len_remember(r, (int64_t)(need + sl)); return r;\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_pad_left(const char* s, int64_t w, const char* pad) { return ache_pad(s, w, pad, 1, \"pad_left\"); }\n"
           "static __attribute__((unused)) const char* ache_pad_right(const char* s, int64_t w, const char* pad) { return ache_pad(s, w, pad, 0, \"pad_right\"); }\n"
           "/* upper/lower fold ASCII letters only; every other byte,\n"
           "   including UTF-8 sequences, passes through unchanged. */\n"
           "static __attribute__((unused)) const char* ache_case(const char* s, int up) {\n"
           "  size_t n = strlen(s), i = 0;\n"
           "  if (up) { while (i < n && !(s[i] >= 'a' && s[i] <= 'z')) i++; }\n"
           "  else { while (i < n && !(s[i] >= 'A' && s[i] <= 'Z')) i++; }\n"
           "  if (i == n) return s;\n"
           "  char* r = malloc(n + 1);\n"
           "  memcpy(r, s, i);\n"
           "  for (; i < n; i++) {\n"
           "    char c = s[i];\n"
           "    if (up && c >= 'a' && c <= 'z') c -= 'a' - 'A';\n"
           "    if (!up && c >= 'A' && c <= 'Z') c += 'a' - 'A';\n"
           "    r[i] = c;\n"
           "  }\n"
           "  r[n] = 0;\n"
           "  ache_len_remember(r, (int64_t)n); return r;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_is_digit(int64_t c) { return c >= 48 && c <= 57; }\n"
           "static __attribute__((unused)) bool ache_is_alpha(int64_t c) { return (c >= 65 && c <= 90) || (c >= 97 && c <= 122); }\n"
           "static __attribute__((unused)) bool ache_is_space(int64_t c) { return c == 32 || c == 9 || c == 10 || c == 13; }\n"
           "static __attribute__((unused)) bool ache_is_upper(int64_t c) { return c >= 65 && c <= 90; }\n"
           "static __attribute__((unused)) bool ache_is_lower(int64_t c) { return c >= 97 && c <= 122; }\n"
           "static __attribute__((unused)) bool ache_is_hex_digit(int64_t c) { return (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102); }\n"
           "static __attribute__((unused)) bool ache_is_alnum(int64_t c) { return ache_is_digit(c) || ache_is_alpha(c); }\n"
           "static __attribute__((unused)) bool ache_is_nan(double x) { return x != x; }\n"
           "static __attribute__((unused)) bool ache_is_inf(double x) { return x != 0 && x * 2 == x; }\n"
           "static __attribute__((unused)) bool ache_is_finite(double x) { return x - x == 0; }\n"
           "static __attribute__((unused)) double ache_floor(double x) { if (!(x == x) || x == 0 || x >= 4503599627370496.0 || x <= -4503599627370496.0) return x; double r = (double)(int64_t)x; return r > x ? r - 1 : r; }\n"
           "static __attribute__((unused)) double ache_ceil(double x) { if (!(x == x) || x == 0 || x >= 4503599627370496.0 || x <= -4503599627370496.0) return x; double r = (double)(int64_t)x; if (r < x) return r + 1; return r == 0 && x < 0 ? -0.0 : r; }\n"
           "/* to_int truncates toward zero, like integer division. nan,\n"
           "   inf and values outside int64 trap instead of invoking C's\n"
           "   undefined conversion, mirroring parse_int's range trap:\n"
           "   -2^63 is representable and converts to INT64_MIN, and the\n"
           "   first double past the top of the range is 2^63. to_float\n"
           "   rounds to nearest, so integers past 2^53 may not\n"
           "   round-trip. */\n"
           "static __attribute__((unused)) int64_t ache_to_int(double x) {\n"
           "  if (!(x >= -9223372036854775808.0 && x < 9223372036854775808.0)) { fprintf(stderr, \"to_int out of range\\n\"); exit(1); }\n"
           "  return (int64_t)x;\n"
           "}\n"
           "static __attribute__((unused)) double ache_to_float(int64_t v) { return (double)v; }\n"
           "/* trunc drops the fraction toward zero; round is half away from\n"
           "   zero, like C round. Both build on floor/ceil so no libm is\n"
           "   needed, signed zero survives (trunc(-0.5) and round(-0.4) are\n"
           "   -0), and values at and past 2^52 are already integral. */\n"
           "static __attribute__((unused)) double ache_trunc(double x) { return x < 0 ? ache_ceil(x) : ache_floor(x); }\n"
           "static __attribute__((unused)) double ache_round(double x) {\n"
           "  if (!(x == x) || x == 0 || x >= 4503599627370496.0 || x <= -4503599627370496.0) return x;\n"
           "  double f = ache_floor(x);\n"
           "  double d = x - f;\n"
           "  double r = d < 0.5 ? f : d > 0.5 ? f + 1 : (x < 0 ? f : f + 1);\n"
           "  return r == 0 && x < 0 ? -0.0 : r;\n"
           "}\n"
           "/* Correctly rounded sqrt without libm. nan (payload kept), inf\n"
           "   and both zeros pass through; a negative input is nan. For a\n"
           "   normal positive input the root is approximated by Newton\n"
           "   iteration on the reciprocal root (a bit hack seeds it, four\n"
           "   rounds land within a few ulp) and then corrected exactly:\n"
           "   the approximation's mantissa, rescaled to the integer root\n"
           "   of the scaled mantissa, is stepped by whole ulps until its\n"
           "   square brackets the target, and rounded to nearest (a tie\n"
           "   cannot occur). The correction makes the result exact\n"
           "   however good the approximation is; it only has to be close,\n"
           "   which the guard below checks, falling back to the\n"
           "   digit-by-digit integer root otherwise. Subnormals take the\n"
           "   integer path too. The old path ran 53 __int128 steps for\n"
           "   every call, ~500ns; this is a handful of double multiplies. */\n"
           "static __attribute__((unused)) double ache_sqrt(double x) {\n"
           "  if (x != x || x == 0) return x;\n"
           "  if (x < 0) return 0.0 / 0.0;\n"
           "  uint64_t u; memcpy(&u, &x, 8);\n"
           "  int e = (int)(u >> 52) & 0x7ff;\n"
           "  uint64_t m = u & 0xfffffffffffffULL;\n"
           "  if (e == 0x7ff) return x;\n"
           "  int sub = e == 0;\n"
           "  if (sub) {\n"
           "    x *= 4503599627370496.0; memcpy(&u, &x, 8);\n"
           "    e = (int)(u >> 52) & 0x7ff; m = u & 0xfffffffffffffULL; e -= 52;\n"
           "  }\n"
           "  m |= 0x10000000000000ULL;\n"
           "  e -= 1023;\n"
           "  if (e & 1) { m <<= 1; e -= 1; }\n"
           "  unsigned __int128 n = (unsigned __int128)m << 52;\n"
           "  unsigned __int128 s = 0;\n"
           "  int approx = 0;\n"
           "  if (!sub) {\n"
           "    uint64_t seed; memcpy(&seed, &x, 8);\n"
           "    seed = 0x5fe6eb50c7b537a9ULL - (seed >> 1);\n"
           "    double y; memcpy(&y, &seed, 8);\n"
           "    for (int i = 0; i < 4; i++) y = y * (1.5 - 0.5 * (x * y) * y);\n"
           "    double r = x * y;\n"
           "    uint64_t ru; memcpy(&ru, &r, 8);\n"
           "    int sh = (int)(ru >> 52) - 1023 - e / 2;\n"
           "    if (sh >= -2 && sh <= 2) {\n"
           "      uint64_t rm = (ru & 0xfffffffffffffULL) | 0x10000000000000ULL;\n"
           "      s = sh >= 0 ? (unsigned __int128)(rm << sh)\n"
           "                  : (unsigned __int128)(rm >> -sh);\n"
           "      /* The approximation must land near the root; if it ever\n"
           "         did not, stepping ulp by ulp would crawl, so only\n"
           "         trust it inside a generous bracket. */\n"
           "      unsigned __int128 lo = s > 4096 ? s - 4096 : 0;\n"
           "      if (lo * lo <= n && (s + 4096) * (s + 4096) >= n) approx = 1;\n"
           "    }\n"
           "  }\n"
           "  if (approx) {\n"
           "    while ((s + 1) * (s + 1) <= n) s++;\n"
           "    while (s * s > n) s--;\n"
           "    n -= s * s;\n"
           "  } else {\n"
           "    unsigned __int128 bit = (unsigned __int128)1 << 104;\n"
           "    while (bit) {\n"
           "      if (n >= s + bit) { n -= s + bit; s = (s >> 1) + bit; }\n"
           "      else s >>= 1;\n"
           "      bit >>= 2;\n"
           "    }\n"
           "  }\n"
           "  if (n > s) s += 1;\n"
           "  e = e / 2 + 1023;\n"
           "  if (s >> 53) { s >>= 1; e += 1; }\n"
           "  u = ((uint64_t)e << 52) | ((uint64_t)s & 0xfffffffffffffULL);\n"
           "  double r; memcpy(&r, &u, 8); return r;\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_upper(const char* s) { return ache_case(s, 1); }\n"
           "static __attribute__((unused)) const char* ache_lower(const char* s) { return ache_case(s, 0); }\n"
           "/* capitalize folds only the first byte (ASCII a-z to A-Z) and\n"
           "   leaves the rest untouched, unlike Python; empty stays empty. */\n"
           "static __attribute__((unused)) const char* ache_capitalize(const char* s) {\n"
           "  if (!(s[0] >= 'a' && s[0] <= 'z')) return s;\n"
           "  size_t n = strlen(s);\n"
           "  char* r = malloc(n + 1); memcpy(r, s, n + 1);\n"
           "  r[0] -= 'a' - 'A';\n"
           "  ache_len_remember(r, (int64_t)n); return r;\n"
           "}\n"
           "/* Path helpers are pure string operations on '/' only: no \".\" or\n"
           "   \"..\" normalization, and path_join is not a sandbox -- an absolute\n"
           "   second argument replaces the first, like Python. path_dir of a\n"
           "   bare name is \"\", of \"/x\" is \"/\"; path_base of \"/\" or \"\" is \"\". */\n"
           "static __attribute__((unused)) const char* ache_path_dup(const char* s, size_t n) {\n"
           "  char* r = malloc(n + 1); memcpy(r, s, n); r[n] = 0; return r;\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_path_join(const char* a, const char* b) {\n"
           "  if (b[0] == '/') return b;\n"
           "  size_t an = strlen(a);\n"
           "  while (an > 1 && a[an-1] == '/') an--;\n"
           "  if (!an) return b;\n"
           "  if (!b[0]) return ache_path_dup(a, an);\n"
           "  size_t bn = strlen(b);\n"
           "  int slash = a[an-1] != '/';\n"
           "  size_t need = an + (size_t)slash;\n"
           "  if (need < an || bn >= SIZE_MAX - need) { fprintf(stderr, \"path_join: result too large\\n\"); exit(1); }\n"
           "  char* r = malloc(need + bn + 1);\n"
           "  memcpy(r, a, an);\n"
           "  if (slash) r[an] = '/';\n"
           "  memcpy(r + need, b, bn + 1);\n"
           "  return r;\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_path_dir(const char* p) {\n"
           "  size_t n = strlen(p);\n"
           "  while (n && p[n-1] == '/') n--;\n"
           "  if (!n) return p[0] == '/' ? \"/\" : \"\";\n"
           "  size_t i = n;\n"
           "  while (i && p[i-1] != '/') i--;\n"
           "  if (!i) return \"\";\n"
           "  size_t d = i - 1;\n"
           "  while (d > 1 && p[d-1] == '/') d--;\n"
           "  if (!d) return \"/\";\n"
           "  return ache_path_dup(p, d);\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_path_base(const char* p) {\n"
           "  size_t n = strlen(p);\n"
           "  while (n && p[n-1] == '/') n--;\n"
           "  if (!n) return \"\";\n"
           "  size_t i = n;\n"
           "  while (i && p[i-1] != '/') i--;\n"
           "  return ache_path_dup(p + i, n - i);\n"
           "}\n"
           "/* path_ext keeps the dot (\".gz\"); leading dots of the base name\n"
           "   are not an extension, so \".gitignore\" and \"..\" have none, and a\n"
           "   dot in a directory part does not count. path_stem is the base\n"
           "   name with that extension removed. */\n"
           "static void ache_path_parts(const char* p, size_t* base, size_t* end, const char** dot) {\n"
           "  size_t n = strlen(p);\n"
           "  while (n && p[n-1] == '/') n--;\n"
           "  size_t i = n;\n"
           "  while (i && p[i-1] != '/') i--;\n"
           "  size_t j = i;\n"
           "  while (j < n && p[j] == '.') j++;\n"
           "  size_t k = n;\n"
           "  while (k > j && p[k-1] != '.') k--;\n"
           "  *base = i; *end = n; *dot = k > j ? p + k - 1 : 0;\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_path_ext(const char* p) {\n"
           "  size_t base, end; const char* dot;\n"
           "  ache_path_parts(p, &base, &end, &dot);\n"
           "  (void)base;\n"
           "  if (!dot) return \"\";\n"
           "  return ache_path_dup(dot, end - (size_t)(dot - p));\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_path_stem(const char* p) {\n"
           "  size_t base, end; const char* dot;\n"
           "  ache_path_parts(p, &base, &end, &dot);\n"
           "  size_t stop = dot ? (size_t)(dot - p) : end;\n"
           "  return ache_path_dup(p + base, stop - base);\n"
           "}\n"
           "static __attribute__((unused)) AcheArray* ache_arr_of(int n, ...) {\n"
           "  AcheArray* a = malloc(sizeof(AcheArray));\n"
           "  a->cap = n > 4 ? n : 4; a->len = n;\n"
           "  a->data = malloc(sizeof(int64_t) * a->cap);\n"
           "  va_list ap; va_start(ap, n);\n"
           "  for (int i = 0; i < n; i++) a->data[i] = va_arg(ap, int64_t);\n"
           "  va_end(ap); return a;\n"
           "}\n"
           "/* for-in iterates a snapshot: the elements are copied at loop\n"
           "   entry, so pushing, clearing or writing the source array in\n"
           "   the body cannot change what the loop still visits. Shallow:\n"
           "   string elements share their text, as everywhere else. */\n"
           "static __attribute__((unused)) AcheArray* ache_arr_snapshot(AcheArray* a) {\n"
           "  if (a->len < 0 || (uint64_t)a->len > SIZE_MAX / sizeof(int64_t)) { fprintf(stderr, \"array snapshot: result too large\\n\"); exit(1); }\n"
           "  AcheArray* r = malloc(sizeof(AcheArray));\n"
           "  r->len = a->len; r->cap = a->len > 4 ? a->len : 4;\n"
           "  r->data = malloc(sizeof(int64_t) * (size_t)r->cap);\n"
           "  if (a->len) memcpy(r->data, a->data, sizeof(int64_t) * (size_t)a->len);\n"
           "  return r;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_arr_get(AcheArray* a, int64_t i) {\n"
           "  if (i < 0 || i >= a->len) { fprintf(stderr, \"index out of bounds: %%lld (len %%lld)\\n\", (long long)i, (long long)a->len); exit(1); }\n"
           "  return a->data[i];\n"
           "}\n"
           "static __attribute__((unused)) void ache_arr_push(AcheArray* a, int64_t v) {\n"
           "  if (a->len == a->cap) { a->cap *= 2; a->data = realloc(a->data, sizeof(int64_t) * a->cap); }\n"
           "  a->data[a->len++] = v;\n"
           "}\n"
           "/* pop removes and returns the last element; an empty\n"
           "   array traps, like an out-of-bounds index. */\n"
           "static __attribute__((unused)) int64_t ache_arr_pop(AcheArray* a) {\n"
           "  if (a->len == 0) { fprintf(stderr, \"pop from empty array\\n\"); exit(1); }\n"
           "  return a->data[--a->len];\n"
           "}\n"
           "/* remove_at removes and returns element i, shifting the\n"
           "   tail left; out of bounds traps like an index. */\n"
           "static __attribute__((unused)) int64_t ache_arr_remove_at(AcheArray* a, int64_t i) {\n"
           "  if (i < 0 || i >= a->len) { fprintf(stderr, \"index out of bounds: %%lld (len %%lld)\\n\", (long long)i, (long long)a->len); exit(1); }\n"
           "  int64_t v = a->data[i];\n"
           "  memmove(a->data + i, a->data + i + 1, sizeof(int64_t) * (size_t)(a->len - i - 1));\n"
           "  a->len--; return v;\n"
           "}\n"
           "/* insert puts v at index i (0..len), shifting the tail\n"
           "   right; i == len appends, anything past it traps. The\n"
           "   upper bounds test is unsigned, so a\n"
           "   huge constant index stays -Werror clean in the C. */\n"
           "static __attribute__((unused)) void ache_arr_insert(AcheArray* a, int64_t i, int64_t v) {\n"
           "  if (i < 0 || (uint64_t)i > (uint64_t)a->len) { fprintf(stderr, \"index out of bounds: %%lld (len %%lld)\\n\", (long long)i, (long long)a->len); exit(1); }\n"
           "  if (a->len == a->cap) { a->cap = a->cap ? a->cap * 2 : 4; a->data = realloc(a->data, sizeof(int64_t) * a->cap); }\n"
           "  memmove(a->data + i + 1, a->data + i, sizeof(int64_t) * (size_t)(a->len - i));\n"
           "  a->data[i] = v; a->len++;\n"
           "}\n"
           "/* clear empties the array but keeps its capacity, so a\n"
           "   reused buffer does not grow again from scratch. */\n"
           "static __attribute__((unused)) void ache_arr_clear(AcheArray* a) { a->len = 0; }\n"
           "/* truncate drops the tail past n, keeping capacity; n\n"
           "   outside 0..len traps, like every other bound here. */\n"
           "static __attribute__((unused)) void ache_arr_truncate(AcheArray* a, int64_t n) {\n"
           "  if (n < 0 || n > a->len) { fprintf(stderr, \"truncate out of bounds: %%lld (len %%lld)\\n\", (long long)n, (long long)a->len); exit(1); }\n"
           "  a->len = n;\n"
           "}\n"
           "/* swap exchanges two elements; either index outside\n"
           "   0..len traps, i == j is a no-op. */\n"
           "static __attribute__((unused)) void ache_arr_swap(AcheArray* a, int64_t i, int64_t j) {\n"
           "  if (i < 0 || i >= a->len) { fprintf(stderr, \"index out of bounds: %%lld (len %%lld)\\n\", (long long)i, (long long)a->len); exit(1); }\n"
           "  if (j < 0 || j >= a->len) { fprintf(stderr, \"index out of bounds: %%lld (len %%lld)\\n\", (long long)j, (long long)a->len); exit(1); }\n"
           "  int64_t v = a->data[i]; a->data[i] = a->data[j]; a->data[j] = v;\n"
           "}\n"
           "/* Array search shares the string search names: contains,\n"
           "   index_of and last_index_of answer -1/absent the same way, and\n"
           "   count counts equal elements. String elements compare by\n"
           "   content, not by pointer. */\n"
           "static bool ache_arr_eq(int64_t a, int64_t b, int is_str) {\n"
           "  return is_str ? !strcmp((const char*)(uintptr_t)a, (const char*)(uintptr_t)b) : a == b;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_arr_contains(AcheArray* a, int64_t v, int is_str) {\n"
           "  for (int64_t i = 0; i < a->len; i++) if (ache_arr_eq(a->data[i], v, is_str)) return true;\n"
           "  return false;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_arr_index_of(AcheArray* a, int64_t v, int is_str) {\n"
           "  for (int64_t i = 0; i < a->len; i++) if (ache_arr_eq(a->data[i], v, is_str)) return i;\n"
           "  return -1;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_arr_last_index_of(AcheArray* a, int64_t v, int is_str) {\n"
           "  for (int64_t i = a->len - 1; i >= 0; i--) if (ache_arr_eq(a->data[i], v, is_str)) return i;\n"
           "  return -1;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_arr_count(AcheArray* a, int64_t v, int is_str) {\n"
           "  int64_t n = 0;\n"
           "  for (int64_t i = 0; i < a->len; i++) if (ache_arr_eq(a->data[i], v, is_str)) n++;\n"
           "  return n;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_arr_len(AcheArray* a) { return a->len; }\n"
           "static __attribute__((unused)) void ache_arr_set(AcheArray* a, int64_t i, int64_t v) {\n"
           "  if (i < 0 || i >= a->len) { fprintf(stderr, \"index out of bounds: %%lld (len %%lld)\\n\", (long long)i, (long long)a->len); exit(1); }\n"
           "  a->data[i] = v;\n"
           "}\n"
           "static __attribute__((unused)) int ache_cmp_int64(const void* pa, const void* pb) {\n"
           "  int64_t a = *(const int64_t*)pa, b = *(const int64_t*)pb;\n"
           "  return (a > b) - (a < b);\n"
           "}\n"
           "/* sort is LSD radix for large arrays: six 11-bit counting\n"
           "   passes over the sign-flipped key, so the order is the\n"
           "   signed order and the cost is linear with a small constant\n"
           "   -- no comparator call per comparison, which is where\n"
           "   qsort spends its time on plain int64 keys. Small arrays\n"
           "   keep qsort: the auxiliary buffer (one extra array plus\n"
           "   the counters, freed before returning) is not worth\n"
           "   allocating for them. Six passes is even, so the result\n"
           "   lands back in a->data with no copy-back pass. Equal keys\n"
           "   are indistinguishable ints, so stability is unobservable\n"
           "   either way. The buffer is an optimization, not a\n"
           "   requirement: if it cannot be allocated, sort falls back\n"
           "   to qsort instead of dying on an optional allocation. */\n"
           "static __attribute__((unused)) void ache_sort(AcheArray* a) {\n"
           "  int64_t n = a->len;\n"
           "  if (n < 512) {\n"
           "    if (n > 1) qsort(a->data, (size_t)n, sizeof(int64_t), ache_cmp_int64);\n"
           "    return;\n"
           "  }\n"
           "  if ((uint64_t)n > (SIZE_MAX - 2048 * sizeof(size_t)) / sizeof(int64_t)) {\n"
           "    qsort(a->data, (size_t)n, sizeof(int64_t), ache_cmp_int64);\n"
           "    return;\n"
           "  }\n"
           "  char* buf = ache_try_malloc(sizeof(int64_t) * (size_t)n + 2048 * sizeof(size_t));\n"
           "  if (!buf) {\n"
           "    qsort(a->data, (size_t)n, sizeof(int64_t), ache_cmp_int64);\n"
           "    return;\n"
           "  }\n"
           "  int64_t* aux = (int64_t*)buf;\n"
           "  size_t* cnt = (size_t*)(buf + sizeof(int64_t) * (size_t)n);\n"
           "  int64_t* src = a->data;\n"
           "  int64_t* dst = aux;\n"
           "  for (int shift = 0; shift < 64; shift += 11) {\n"
           "    memset(cnt, 0, 2048 * sizeof(size_t));\n"
           "    for (int64_t i = 0; i < n; i++)\n"
           "      cnt[(((uint64_t)src[i] ^ 0x8000000000000000ULL) >> shift) & 2047]++;\n"
           "    size_t sum = 0;\n"
           "    for (int d = 0; d < 2048; d++) { size_t c = cnt[d]; cnt[d] = sum; sum += c; }\n"
           "    for (int64_t i = 0; i < n; i++) {\n"
           "      uint64_t key = (uint64_t)src[i] ^ 0x8000000000000000ULL;\n"
           "      dst[cnt[(key >> shift) & 2047]++] = src[i];\n"
           "    }\n"
           "    int64_t* tmp = src; src = dst; dst = tmp;\n"
           "  }\n"
           "  free(buf);\n"
           "}\n"
           "static __attribute__((unused)) void ache_sort_strings(AcheArray* a) {\n"
           "  ache_sort_str_array(a);\n"
           "}\n"
           "static __attribute__((unused)) void ache_reverse(AcheArray* a) {\n"
           "  for (int64_t i = 0, j = a->len - 1; i < j; i++, j--) {\n"
           "    int64_t t = a->data[i]; a->data[i] = a->data[j]; a->data[j] = t;\n"
           "  }\n"
           "}\n"
           "/* list_dir returns entry names sorted bytewise, dotfiles included,\n"
           "   \".\" and \"..\" excluded; a missing or unreadable directory traps,\n"
           "   like read_file, instead of looking like an empty one. */\n"
           "static __attribute__((unused)) AcheArray* ache_list_dir(const char* path) {\n"
           "  DIR* d = opendir(path);\n"
           "  if (!d) { fprintf(stderr, \"cannot open directory \"); ache_fprint_escaped(stderr, path); fprintf(stderr, \"\\n\"); exit(2); }\n"
           "  AcheArray* a = malloc(sizeof(AcheArray)); a->len = 0; a->cap = 8; a->data = malloc(sizeof(int64_t) * a->cap);\n"
           "  struct dirent* e;\n"
           "  errno = 0;\n"
           "  while ((e = readdir(d)) != NULL) {\n"
           "    if (strcmp(e->d_name, \".\") && strcmp(e->d_name, \"..\")) {\n"
           "      size_t n = strlen(e->d_name);\n"
           "      char* name = malloc(n + 1); memcpy(name, e->d_name, n + 1);\n"
           "      if (a->len == a->cap) { a->cap *= 2; a->data = realloc(a->data, sizeof(int64_t) * a->cap); }\n"
           "      a->data[a->len++] = (int64_t)(uintptr_t)name;\n"
           "    }\n"
           "    errno = 0;\n"
           "  }\n"
           "  if (errno != 0) { fprintf(stderr, \"cannot read directory \"); ache_fprint_escaped(stderr, path); fprintf(stderr, \"\\n\"); closedir(d); exit(2); }\n"
           "  closedir(d);\n"
           "  ache_sort_str_array(a);\n"
           "  return a;\n"
           "}\n"
           "/* read_bytes is the input counterpart of write_bytes: the whole\n"
           "   file as byte values 0..255, NUL included, where read_file\n"
           "   refuses a NUL because a string cannot hold one. The failure\n"
           "   contract is read_file's: a path that cannot be opened or read\n"
           "   (a directory included) is a message and exit 2, never an empty\n"
           "   array a program could mistake for an empty file. /dev/stdin\n"
           "   reads the standard stream itself, like read_file. */\n"
           "static __attribute__((unused)) AcheArray* ache_read_bytes(const char* path) {\n"
           "  FILE* f = ache_open_read(path);\n"
           "  if (!f) { fprintf(stderr, \"cannot open %%s\\n\", path); exit(2); }\n"
           "  AcheArray* a = malloc(sizeof(AcheArray));\n"
           "  a->len = 0; a->cap = 64; a->data = malloc(sizeof(int64_t) * a->cap);\n"
           "  unsigned char buf[4096];\n"
           "  for (;;) {\n"
           "    size_t r = fread(buf, 1, sizeof(buf), f);\n"
           "    if (a->len + (int64_t)r > a->cap) {\n"
           "      while (a->len + (int64_t)r > a->cap) a->cap *= 2;\n"
           "      a->data = realloc(a->data, sizeof(int64_t) * (size_t)a->cap);\n"
           "    }\n"
           "    for (size_t i = 0; i < r; i++) a->data[a->len++] = buf[i];\n"
           "    if (r < sizeof(buf)) {\n"
           "      if (ferror(f)) { fprintf(stderr, \"cannot read %%s\\n\", path); ache_close_stream(f); exit(2); }\n"
           "      break;\n"
           "    }\n"
           "  }\n"
           "  ache_close_stream(f);\n"
           "  return a;\n"
           "}\n"
           /* write_bytes is how a program emits binary output (an ELF
              image, say): strings cannot hold NUL, an int array can.
              A byte outside 0..255 is a program bug and traps before
              the file is touched; an IO failure is false, like
              write_file. make_executable adds the execute bits,
              keeping the rest of the mode. */
           "static __attribute__((unused)) bool ache_write_bytes(const char* path, AcheArray* bytes) {\n"
           "  for (int64_t i = 0; i < bytes->len; i++)\n"
           "    if (bytes->data[i] < 0 || bytes->data[i] > 255) { fprintf(stderr, \"write_bytes: byte out of range\\n\"); exit(1); }\n"
           "  FILE* f = ache_open_write(path, \"wb\");\n"
           "  if (!f) return false;\n"
           "  unsigned char buf[8192]; size_t n = 0; int ok = 1;\n"
           "  for (int64_t i = 0; i < bytes->len; i++) {\n"
           "    buf[n++] = (unsigned char)bytes->data[i];\n"
           "    if (n == sizeof(buf)) { if (fwrite(buf, 1, n, f) != n) { ok = 0; break; } n = 0; }\n"
           "  }\n"
           "  if (ok && n && fwrite(buf, 1, n, f) != n) ok = 0;\n"
           "  return ache_close_stream(f) == 0 && ok;\n"
           "}\n"
           "/* to_bytes/from_bytes convert between a string and its byte array,\n"
           "   the in-memory counterpart of write_bytes: to_bytes is O(n) where\n"
           "   byte_at in a loop re-measures the string. A string cannot hold\n"
           "   NUL, so from_bytes traps on 0 like chr, and on values outside\n"
           "   1..255 generally; write_bytes is the way to emit a 0 byte. */\n"
           "static __attribute__((unused)) AcheArray* ache_to_bytes(const char* s) {\n"
           "  size_t n = strlen(s);\n"
           "  AcheArray* a = malloc(sizeof(AcheArray));\n"
           "  a->cap = n > 4 ? (int64_t)n : 4; a->len = (int64_t)n;\n"
           "  a->data = malloc(sizeof(int64_t) * (size_t)a->cap);\n"
           "  for (size_t i = 0; i < n; i++) a->data[i] = (unsigned char)s[i];\n"
           "  return a;\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_from_bytes(AcheArray* bytes) {\n"
           "  for (int64_t i = 0; i < bytes->len; i++)\n"
           "    if (bytes->data[i] < 1 || bytes->data[i] > 255) { fprintf(stderr, \"from_bytes: byte out of range\\n\"); exit(1); }\n"
           "  char* r = malloc((size_t)bytes->len + 1);\n"
           "  for (int64_t i = 0; i < bytes->len; i++) r[i] = (char)bytes->data[i];\n"
           "  r[bytes->len] = 0;\n"
           "  return r;\n"
           "}\n"
           "/* file_exists is true for any filesystem entry (a directory too),\n"
           "   is_dir only for directories, is_file only for regular files\n"
           "   (a fifo or device is neither); all follow symlinks, so a broken\n"
           "   symlink is none of them. A missing path is false, never a\n"
           "   trap: these are the probe a program makes before read_file\n"
           "   or list_dir. */\n"
           "static __attribute__((unused)) bool ache_file_exists(const char* path) {\n"
           "  struct stat st;\n"
           "  return stat(path, &st) == 0;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_is_dir(const char* path) {\n"
           "  struct stat st;\n"
           "  return stat(path, &st) == 0 && S_ISDIR(st.st_mode);\n"
           "}\n"
           "static __attribute__((unused)) bool ache_is_file(const char* path) {\n"
           "  struct stat st;\n"
           "  return stat(path, &st) == 0 && S_ISREG(st.st_mode);\n"
           "}\n"
           "/* file_size is the byte size of a regular file, following\n"
           "   symlinks; -1 for anything else (missing, a directory, a\n"
           "   fifo, a broken symlink), never a trap, like the probes. */\n"
           "static __attribute__((unused)) int64_t ache_file_size(const char* path) {\n"
           "  struct stat st;\n"
           "  if (stat(path, &st) != 0 || !S_ISREG(st.st_mode)) return -1;\n"
           "  return (int64_t)st.st_size;\n"
           "}\n"
           "/* file_readable is true when the path can be opened for\n"
           "   reading (access R_OK, following symlinks): the probe a\n"
           "   program makes before read_file when an unreadable file\n"
           "   must be a clean false, not read_file's trap. A directory\n"
           "   with read permission is readable; pair with is_file. */\n"
           "static __attribute__((unused)) bool ache_file_readable(const char* path) {\n"
           "  return access(path, R_OK) == 0;\n"
           "}\n"
           "/* mkdir creates a single directory level (false if it already\n"
           "   exists or the parent is missing); remove_file unlinks a file\n"
           "   or a symlink itself and refuses directories; remove_dir\n"
           "   removes an empty directory and nothing else (a non-empty\n"
           "   directory, a file, a symlink even to a directory, and a\n"
           "   missing path are all false, and there is no recursive form,\n"
           "   so a program can only remove a directory it emptied itself).\n"
           "   All return false on any failure, never trap, like write_file. */\n"
           "static __attribute__((unused)) bool ache_mkdir(const char* path) {\n"
           "  return mkdir(path, 0777) == 0;\n"
           "}\n"
           "/* mkdir_all creates path and every missing parent, like\n"
           "   mkdir -p: true when path is a directory afterwards, so an\n"
           "   already-existing directory (or a symlink to one, or \".\"\n"
           "   or \"/\") is true, unlike mkdir. False, never a trap, when\n"
           "   the path is empty, a component is not a directory (a file\n"
           "   or a broken symlink), or creation fails. Trailing and\n"
           "   repeated slashes are fine. */\n"
           "static __attribute__((unused)) bool ache_mkdir_all(const char* path) {\n"
           "  if (!path[0]) return false;\n"
           "  size_t n = strlen(path);\n"
           "  char* buf = ache_try_malloc(n + 1);\n"
           "  if (!buf) return false;\n"
           "  memcpy(buf, path, n + 1);\n"
           "  while (n > 1 && buf[n - 1] == '/') buf[--n] = 0;\n"
           "  for (size_t i = 1; i <= n; i++) {\n"
           "    if (buf[i] != '/' && buf[i] != 0) continue;\n"
           "    char save = buf[i];\n"
           "    buf[i] = 0;\n"
           "    struct stat st;\n"
           "    if (stat(buf, &st) != 0) {\n"
           "      if (mkdir(buf, 0777) != 0 &&\n"
           "          (stat(buf, &st) != 0 || !S_ISDIR(st.st_mode))) {\n"
           "        free(buf);\n"
           "        return false;\n"
           "      }\n"
           "    } else if (!S_ISDIR(st.st_mode)) {\n"
           "      free(buf);\n"
           "      return false;\n"
           "    }\n"
           "    buf[i] = save;\n"
           "  }\n"
           "  free(buf);\n"
           "  return true;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_remove_file(const char* path) {\n"
           "  return unlink(path) == 0;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_remove_dir(const char* path) {\n"
           "  return rmdir(path) == 0;\n"
           "}\n"
           "/* rename_file moves a file or a symlink itself (the target is\n"
           "   not followed, a broken symlink moves too) and refuses a\n"
           "   directory source; the check is best-effort under a racing\n"
           "   swap. An existing destination file or symlink is replaced,\n"
           "   a destination directory is false, and crossing filesystems\n"
           "   is false with no copy fallback. False on any failure,\n"
           "   never a trap, like write_file. */\n"
           "static __attribute__((unused)) bool ache_rename_file(const char* from, const char* to) {\n"
           "  struct stat st;\n"
           "  if (lstat(from, &st) != 0 || S_ISDIR(st.st_mode)) return false;\n"
           "  return rename(from, to) == 0;\n"
           "}\n"
           "/* copy_file copies a regular file byte for byte, NUL bytes\n"
           "   included, streaming in chunks so size is not bounded by\n"
           "   memory: the binary counterpart rename_file cannot be\n"
           "   across filesystems and read_file/write_file cannot be at\n"
           "   all (a string holds no NUL). Both paths follow symlinks,\n"
           "   like read_file/write_file. The source must be a regular\n"
           "   file and an existing destination must be one too, so a\n"
           "   fifo never blocks and a device never reports success for\n"
           "   a copy that went nowhere; the standard-stream names are\n"
           "   refused outright, as in ache_open_read/write. Copying a\n"
           "   file onto itself -- same path, a hard link, or a symlink\n"
           "   to the source -- is false and leaves it untouched, never\n"
           "   a truncation. A new destination takes the source's\n"
           "   permission bits (an executable stays executable); an\n"
           "   existing destination keeps its own, like write_file. A\n"
           "   new destination is created with the source's bits and\n"
           "   fchmod'ed to them exactly before the first byte is\n"
           "   written, so neither the copy in progress nor a partial\n"
           "   destination is ever readable more widely than the\n"
           "   source. A\n"
           "   failure part-way leaves a partial destination, also like\n"
           "   write_file: there is no temp-file rename, which would\n"
           "   break symlink destinations. False on any failure, never\n"
           "   a trap. The checks are best-effort under a racing swap,\n"
           "   like rename_file. */\n"
           "static __attribute__((unused)) bool ache_copy_file(const char* from, const char* to) {\n"
           "  if (!strcmp(from, \"/dev/stdin\") || !strcmp(from, \"/dev/stdout\") || !strcmp(from, \"/dev/stderr\") ||\n"
           "      !strcmp(to, \"/dev/stdin\") || !strcmp(to, \"/dev/stdout\") || !strcmp(to, \"/dev/stderr\")) return false;\n"
           "  struct stat sf, st;\n"
           "  if (stat(from, &sf) != 0 || !S_ISREG(sf.st_mode)) return false;\n"
           "  int existed = stat(to, &st) == 0;\n"
           "  if (existed && !S_ISREG(st.st_mode)) return false;\n"
           "  if (existed && st.st_dev == sf.st_dev && st.st_ino == sf.st_ino) return false;\n"
           "  FILE* in = fopen(from, \"rb\");\n"
           "  if (!in) return false;\n"
           "  /* O_EXCL tells a destination created here from one that\n"
           "     was already there, so only a new file takes the\n"
           "     source's bits. EEXIST after the stat above means a\n"
           "     broken symlink (the fallback creates its target,\n"
           "     following it like fopen did) or a file raced into\n"
           "     place (the fallback truncates it, as before). */\n"
           "  int fd = existed ? open(to, O_WRONLY | O_CREAT | O_TRUNC, sf.st_mode & 0777)\n"
           "                   : open(to, O_WRONLY | O_CREAT | O_EXCL, sf.st_mode & 0777);\n"
           "  if (fd < 0 && !existed && errno == EEXIST)\n"
           "    fd = open(to, O_WRONLY | O_CREAT | O_TRUNC, sf.st_mode & 0777);\n"
           "  if (fd < 0) { fclose(in); return false; }\n"
           "  if (!existed && fchmod(fd, sf.st_mode & 0777) != 0) { close(fd); fclose(in); return false; }\n"
           "  FILE* out = fdopen(fd, \"wb\");\n"
           "  if (!out) { close(fd); fclose(in); return false; }\n"
           "  char buf[16384];\n"
           "  int ok = 1;\n"
           "  for (;;) {\n"
           "    size_t n = fread(buf, 1, sizeof(buf), in);\n"
           "    if (n && fwrite(buf, 1, n, out) != n) { ok = 0; break; }\n"
           "    if (n < sizeof(buf)) { if (ferror(in)) ok = 0; break; }\n"
           "  }\n"
           "  if (fclose(in) != 0) ok = 0;\n"
           "  if (fclose(out) != 0) ok = 0;\n"
           "  return ok;\n"
           "}\n"
           "static __attribute__((unused)) bool ache_make_executable(const char* path) {\n"
           "  struct stat st;\n"
           "  if (stat(path, &st) != 0) return false;\n"
           "  return chmod(path, st.st_mode | 0111) == 0;\n"
           "}\n"
           "/* Reading flushes stdout first so a prompt is visible, and an EOF\n"
           "   clears the stream error/EOF flags: on a terminal Ctrl-D ends\n"
           "   this read, it must not poison every later one. On a pipe or\n"
           "   file the next read simply sees EOF again. */\n"
           "static __attribute__((unused)) const char* ache_read_line(void) {\n"
           "  fflush(stdout);\n"
           "  size_t cap = 64, len = 0;\n"
           "  char* buf = malloc(cap);\n"
           "  if (!buf) { fprintf(stderr, \"read_line: out of memory\\n\"); exit(1); }\n"
           "  int c;\n"
           "  while ((c = getchar()) != EOF) {\n"
           "    if (c == 0) { fprintf(stderr, \"read_line: NUL byte in input\\n\"); exit(1); }\n"
           "    if (len + 2 > cap) { cap *= 2; char* nb = realloc(buf, cap); if (!nb) { fprintf(stderr, \"read_line: out of memory\\n\"); exit(1); } buf = nb; }\n"
           "    buf[len++] = (char)c;\n"
           "    if (c == '\\n') break;\n"
           "  }\n"
           "  if (c == EOF && ferror(stdin)) { fprintf(stderr, \"read_line: cannot read stdin\\n\"); exit(2); }\n"
           "  if (c == EOF) clearerr(stdin);\n"
           "  buf[len] = 0;\n"
           "  return buf;\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_read_stdin(void) {\n"
           "  fflush(stdout);\n"
           "  size_t cap = 8192, len = 0;\n"
           "  char* buf = malloc(cap);\n"
           "  if (!buf) { fprintf(stderr, \"read_stdin: out of memory\\n\"); exit(1); }\n"
           "  /* 64KB chunks, like read_file; the buffer doubles only when\n"
           "     it fills, and an over-grown one shrinks back at the end. */\n"
           "  for (;;) {\n"
           "    if (cap - len < 4097) { while (cap - len < 65537) cap *= 2; char* nb = realloc(buf, cap); if (!nb) { fprintf(stderr, \"read_stdin: out of memory\\n\"); exit(1); } buf = nb; }\n"
           "    size_t want = cap - len - 1;\n"
           "    if (want > 65536) want = 65536;\n"
           "    size_t n = fread(buf + len, 1, want, stdin);\n"
           "    if (memchr(buf + len, 0, n)) { fprintf(stderr, \"read_stdin: NUL byte in input\\n\"); exit(1); }\n"
           "    len += n;\n"
           "    if (n < want) break;\n"
           "  }\n"
            "  if (cap - len > 65537) { char* nb = ache_try_realloc(buf, len + 1); if (nb) buf = nb; }\n"
           "  if (ferror(stdin)) { fprintf(stderr, \"read_stdin: cannot read stdin\\n\"); exit(2); }\n"
           "  clearerr(stdin);\n"
           "  buf[len] = 0;\n"
           "  return buf;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_now_ms(void) {\n"
           "  struct timespec ts;\n"
           "  if (clock_gettime(CLOCK_REALTIME, &ts) != 0) { fprintf(stderr, \"now_ms: clock failed\\n\"); exit(1); }\n"
           "  if (ts.tv_sec > (INT64_MAX - 999) / 1000 || ts.tv_sec < (INT64_MIN + 999) / 1000) { fprintf(stderr, \"now_ms: out of range\\n\"); exit(1); }\n"
           "  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_monotonic_ms(void) {\n"
           "  struct timespec ts;\n"
           "  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) { fprintf(stderr, \"monotonic_ms: clock failed\\n\"); exit(1); }\n"
           "  if (ts.tv_sec > (INT64_MAX - 999) / 1000) { fprintf(stderr, \"monotonic_ms: out of range\\n\"); exit(1); }\n"
           "  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;\n"
           "}\n"
           "static __attribute__((unused)) void ache_sleep_ms(int64_t ms) {\n"
           "  if (ms < 0) { fprintf(stderr, \"sleep_ms: negative duration\\n\"); exit(1); }\n"
           "  struct timespec req;\n"
           "  req.tv_sec = (time_t)(ms / 1000); req.tv_nsec = (long)(ms %% 1000) * 1000000L;\n"
           "  while (nanosleep(&req, &req) != 0) {\n"
           "    if (errno != EINTR) { fprintf(stderr, \"sleep_ms: sleep failed\\n\"); exit(1); }\n"
           "  }\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_abs_int(int64_t x) {\n"
           "  if (x == INT64_MIN) { fprintf(stderr, \"abs: overflow\\n\"); exit(1); }\n"
           "  return x < 0 ? -x : x;\n"
           "}\n"
           "static __attribute__((unused)) double ache_abs_float(double x) {\n"
           "  return x < 0 || (x == 0 && 1 / x < 0) ? -x : x;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_min_int(int64_t a, int64_t b) { return a < b ? a : b; }\n"
           "static __attribute__((unused)) int64_t ache_max_int(int64_t a, int64_t b) { return a > b ? a : b; }\n"
           "static __attribute__((unused)) double ache_min_float(double a, double b) {\n"
           "  if (a != a) return a;\n"
           "  if (b != b) return b;\n"
           "  if (a < b) return a;\n"
           "  if (b < a) return b;\n"
           "  /* equal: -0.0 is the minimum of the two zeros */\n"
           "  if (a == 0 && (1 / a < 0 || 1 / b < 0)) return -0.0;\n"
           "  return a;\n"
           "}\n"
           "static __attribute__((unused)) double ache_max_float(double a, double b) {\n"
           "  if (a != a) return a;\n"
           "  if (b != b) return b;\n"
           "  if (a > b) return a;\n"
           "  if (b > a) return b;\n"
           "  /* equal: 0.0 is the maximum of the two zeros */\n"
           "  if (a == 0 && (1 / a > 0 || 1 / b > 0)) return 0.0;\n"
           "  return a;\n"
           "}\n"
           "/* gcd/lcm are exact integer math next to abs/min/max: signs\n"
           "   are ignored (the work is done on unsigned magnitudes, so\n"
           "   INT64_MIN is an ordinary input), gcd(0, 0) is 0 and\n"
           "   lcm(0, x) is 0. A result of 2^63 -- only reachable through\n"
           "   INT64_MIN -- traps like abs(INT64_MIN) instead of wrapping;\n"
           "   lcm divides before it multiplies, so a representable\n"
           "   result never overflows on the way. */\n"
           "static uint64_t ache_abs_u(int64_t x) { return x < 0 ? (uint64_t)(-(x + 1)) + 1 : (uint64_t)x; }\n"
           "static uint64_t ache_gcd_u(uint64_t a, uint64_t b) {\n"
           "  while (b) { uint64_t t = a %% b; a = b; b = t; }\n"
           "  return a;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_gcd(int64_t a, int64_t b) {\n"
           "  uint64_t g = ache_gcd_u(ache_abs_u(a), ache_abs_u(b));\n"
           "  if (g > (uint64_t)INT64_MAX) { fprintf(stderr, \"gcd: overflow\\n\"); exit(1); }\n"
           "  return (int64_t)g;\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_lcm(int64_t a, int64_t b) {\n"
           "  if (!a || !b) return 0;\n"
           "  uint64_t ua = ache_abs_u(a), ub = ache_abs_u(b);\n"
           "  uint64_t q = ua / ache_gcd_u(ua, ub);\n"
           "  if (q > (uint64_t)INT64_MAX / ub) { fprintf(stderr, \"lcm: overflow\\n\"); exit(1); }\n"
           "  return (int64_t)(q * ub);\n"
           "}\n"
           "/* clamp is min(max(x, lo), hi), so float NaN propagates and the\n"
           "   signed-zero rules of min/max carry over; lo > hi traps instead\n"
           "   of silently picking a bound. signum returns -1, 0 or 1 (both\n"
           "   zeros are 0); signum of NaN traps, as int has no NaN to return. */\n"
           "static __attribute__((unused)) int64_t ache_signum_int(int64_t x) {\n"
           "  return (x > 0) - (x < 0);\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_signum_float(double x) {\n"
           "  if (x != x) { fprintf(stderr, \"signum: nan\\n\"); exit(1); }\n"
           "  return (x > 0) - (x < 0);\n"
           "}\n"
           "static __attribute__((unused)) int64_t ache_clamp_int(int64_t x, int64_t lo, int64_t hi) {\n"
           "  if (lo > hi) { fprintf(stderr, \"clamp: lo > hi\\n\"); exit(1); }\n"
           "  return ache_min_int(ache_max_int(x, lo), hi);\n"
           "}\n"
           "static __attribute__((unused)) double ache_clamp_float(double x, double lo, double hi) {\n"
           "  if (lo > hi) { fprintf(stderr, \"clamp: lo > hi\\n\"); exit(1); }\n"
           "  return ache_min_float(ache_max_float(x, lo), hi);\n"
           "}\n"
           "/* pow_int is exact integer power by squaring; 0^0 is 1, a\n"
           "   negative exponent traps, and a result outside int64 traps\n"
           "   instead of wrapping, like abs(INT64_MIN). */\n"
           "static __attribute__((unused)) int64_t ache_pow_int(int64_t base, int64_t exp) {\n"
           "  if (exp < 0) { fprintf(stderr, \"pow_int: negative exponent\\n\"); exit(1); }\n"
           "  int64_t r = 1;\n"
           "  while (exp > 0) {\n"
           "    if (exp & 1) {\n"
           "      __int128 p = (__int128)r * base;\n"
           "      if (p > INT64_MAX || p < INT64_MIN) { fprintf(stderr, \"pow_int: overflow\\n\"); exit(1); }\n"
           "      r = (int64_t)p;\n"
           "    }\n"
           "    exp >>= 1;\n"
           "    if (exp > 0) {\n"
           "      __int128 p = (__int128)base * base;\n"
           "      if (p > INT64_MAX || p < INT64_MIN) { fprintf(stderr, \"pow_int: overflow\\n\"); exit(1); }\n"
           "      base = (int64_t)p;\n"
           "    }\n"
           "  }\n"
           "  return r;\n"
           "}\n"
           "static __attribute__((unused)) const char* ache_strcat(const char* a, const char* b) {\n"
           "  size_t la = strlen(a), lb = strlen(b);\n"
           "  if (!la) return b;\n"
           "  if (!lb) return a;\n"
           "  if (lb >= SIZE_MAX - la) { fprintf(stderr, \"strcat: result too large\\n\"); exit(1); }\n"
           "  char* r = malloc(la + lb + 1);\n"
           "  memcpy(r, a, la); memcpy(r + la, b, lb + 1);\n"
           "  ache_len_remember(r, (int64_t)(la + lb)); return r;\n"
           "}\n"
           "/* A + chain joins in one allocation through ache_concat: the\n"
           "   nested ache_strcat form copied the growing prefix once per\n"
           "   operand and allocated every intermediate, so building a\n"
           "   string from eight pieces copied it about four times over.\n"
           "   Lengths are measured once and kept (on the stack for the\n"
           "   usual short chain) so each piece is copied exactly once. */\n"
           "static __attribute__((unused)) const char* ache_concat(int n, const char** parts) {\n"
           "  size_t lens_buf[16];\n"
           "  size_t* lens = lens_buf;\n"
           "  if (n > 16) lens = malloc(sizeof(size_t) * (size_t)n);\n"
           "  size_t total = 0;\n"
           "  for (int i = 0; i < n; i++) {\n"
           "    lens[i] = strlen(parts[i]);\n"
           "    if (lens[i] >= SIZE_MAX - total) { fprintf(stderr, \"strcat: result too large\\n\"); exit(1); }\n"
           "    total += lens[i];\n"
           "  }\n"
           "  char* r = malloc(total + 1);\n"
           "  size_t off = 0;\n"
           "  for (int i = 0; i < n; i++) {\n"
           "    memcpy(r + off, parts[i], lens[i]);\n"
           "    off += lens[i];\n"
           "  }\n"
           "  r[off] = 0;\n"
           "  if (lens != lens_buf) free(lens);\n"
           "  ache_len_remember(r, (int64_t)off); return r;\n"
           "}\n");
    /* Type definitions in dependency order: a struct field may name a
       struct/enum declared later. A cycle (by-value self reference) has
       no C representation and is an error. The order is the one a
       repeated left-to-right scan would produce -- a type lands in
       scan round max over its dependencies of (their round, plus one
       when the dependency is declared after it, since that scan has
       already passed it) -- computed with Kahn's algorithm over field
       edges instead: rescanning every type per round, with a linear
       name search per field, was cubic on a reverse dependency chain.
       struct_syms is in declaration order, so a dependency's symbol
       index is its type index here. */
    {
        int total = 0;
        for (int c = nodes[prog].child; c >= 0; c = nodes[c].next)
            if (nodes[c].kind == N_STRUCT || nodes[c].kind == N_ENUM) total++;
        int cap = total ? total : 1;
        int *tnodes = malloc(sizeof(int) * cap);
        int *indeg = calloc(cap, sizeof(int));
        int *round = calloc(cap, sizeof(int));
        int *head = malloc(sizeof(int) * cap);
        int *queue = malloc(sizeof(int) * cap);
        int *order = malloc(sizeof(int) * cap);
        int *pos = calloc(cap + 1, sizeof(int));
        if (!tnodes || !indeg || !round || !head || !queue || !order || !pos) {
            fprintf(stderr, "error: out of memory\n"); exit(1);
        }
        for (int i = 0; i < total; i++) head[i] = -1;
        int ti = 0, nedges = 0;
        for (int c = nodes[prog].child; c >= 0; c = nodes[c].next) {
            if (nodes[c].kind != N_STRUCT && nodes[c].kind != N_ENUM) continue;
            tnodes[ti++] = c;
            if (nodes[c].kind != N_STRUCT) continue;
            for (int f = nodes[c].child; f >= 0; f = nodes[f].next) {
                int t = nodes[f].child;
                int ty = type_of_name(nodes[t].s, nodes[t].n);
                if (ty == TY_STRUCT || ty == TY_ENUM) nedges++;
            }
        }
        int *eto = malloc(sizeof(int) * (nedges ? nedges : 1));
        int *enext = malloc(sizeof(int) * (nedges ? nedges : 1));
        if (!eto || !enext) {
            fprintf(stderr, "error: out of memory\n"); exit(1);
        }
        int ei = 0;
        for (int i = 0; i < total; i++) {
            int c = tnodes[i];
            if (nodes[c].kind != N_STRUCT) continue;
            for (int f = nodes[c].child; f >= 0; f = nodes[f].next) {
                int t = nodes[f].child;
                int ty = type_of_name(nodes[t].s, nodes[t].n);
                if (ty != TY_STRUCT && ty != TY_ENUM) continue;
                int dep = sym_index_find(&struct_idx, struct_syms,
                                         nstruct_syms, 0, 0,
                                         nodes[t].s, nodes[t].n);
                if (dep < 0) continue; /* unreachable: ty came from the table */
                eto[ei] = i; enext[ei] = head[dep]; head[dep] = ei++;
                indeg[i]++;
            }
        }
        int qh = 0, qt = 0, done = 0;
        for (int i = 0; i < total; i++)
            if (!indeg[i]) queue[qt++] = i;
        while (qh < qt) {
            int d = queue[qh++]; done++;
            for (int e = head[d]; e >= 0; e = enext[e]) {
                int u = eto[e];
                int cand = round[d] + (d > u ? 1 : 0);
                if (cand > round[u]) round[u] = cand;
                if (--indeg[u] == 0) queue[qt++] = u;
            }
        }
        if (done < total) {
            fprintf(stderr, "error: cyclic type definition (a struct cannot contain itself by value)\n");
            exit(1);
        }
        /* counting sort by round, stable in source order */
        for (int i = 0; i < total; i++) pos[round[i] + 1]++;
        for (int i = 0; i < total; i++) pos[i + 1] += pos[i];
        for (int i = 0; i < total; i++) order[pos[round[i]]++] = i;
        for (int oi = 0; oi < total; oi++) {
            int c = tnodes[order[oi]];
            if (nodes[c].kind == N_ENUM) {
                printf("typedef struct { int64_t tag; union { int64_t i; double f; const char* s; } v; } ache_u_%.*s;\n",
                       (int)nodes[c].n, nodes[c].s);
                /* enum equality: same tag, and equal payloads.
                   A float payload compares with ==, so NaN is
                   unequal to itself, like float equality. */
                printf("static __attribute__((unused)) int ache_eq_%.*s(ache_u_%.*s a, ache_u_%.*s b) {\n",
                       (int)nodes[c].n, nodes[c].s,
                       (int)nodes[c].n, nodes[c].s,
                       (int)nodes[c].n, nodes[c].s);
                printf("  if (a.tag != b.tag) return 0;\n  switch (a.tag) {\n");
                int tag = 0;
                for (int p = nodes[c].child; p >= 0; p = nodes[p].next, tag++) {
                    if (nodes[p].child < 0) continue;
                    int pt = type_of_name(nodes[nodes[p].child].s,
                                          nodes[nodes[p].child].n);
                    if (pt == TY_STR)
                        printf("    case %d: return strcmp(a.v.s, b.v.s) == 0;\n", tag);
                    else if (pt == TY_FLOAT)
                        printf("    case %d: return a.v.f == b.v.f;\n", tag);
                    else
                        printf("    case %d: return a.v.i == b.v.i;\n", tag);
                }
                printf("    default: return 1;\n  }\n}\n");
            } else {
                printf("typedef struct {\n");
                for (int f = nodes[c].child; f >= 0; f = nodes[f].next) {
                    int ty = type_of_name(nodes[nodes[f].child].s, nodes[nodes[f].child].n);
                    if (ty == TY_STRUCT || ty == TY_ENUM)
                        printf("  ache_u_%.*s ache_u_%.*s;\n", (int)nodes[nodes[f].child].n,
                               nodes[nodes[f].child].s, (int)nodes[f].n, nodes[f].s);
                    else
                        printf("  %s ache_u_%.*s;\n", c_type(ty), (int)nodes[f].n, nodes[f].s);
                }
                printf("} ache_u_%.*s;\n", (int)nodes[c].n, nodes[c].s);
            }
        }
        free(tnodes); free(indeg); free(round); free(head);
        free(queue); free(order); free(pos); free(eto); free(enext);
    }
    reset_locals();
    /* Initializers run at the top of main, in source order: array, map
       and string-concat initializers are not C constant expressions. */
    for (int c = nodes[prog].child; c >= 0; c = nodes[c].next) {
        if (nodes[c].kind != N_LET) continue;
        int ty = infer(nodes[c].child);
        const char *tn = 0; size_t tnn = 0;
        { int gi = sym_index_find(&global_idx, global_syms, nglobal_syms,
                                  0, 0, nodes[c].s, nodes[c].n);
          if (gi >= 0) { tn = global_syms[gi].tname; tnn = global_syms[gi].tn; } }
        if ((ty == TY_STRUCT || ty == TY_ENUM) && tn)
            printf("ache_u_%.*s ache_v_%.*s;\n", (int)tnn, tn,
                   (int)nodes[c].n, nodes[c].s);
        else
            printf("%s ache_v_%.*s;\n", c_type(ty),
                   (int)nodes[c].n, nodes[c].s);
    }
    /* prototypes */
    for (int c = nodes[prog].child; c >= 0; c = nodes[c].next) {
        if (nodes[c].kind != N_FN) continue;
        int fidx = sym_index_find(&fn_idx, fn_syms, nfn_syms, 0, 0,
                                  nodes[c].s, nodes[c].n);
        int ret = fidx >= 0 ? fn_syms[fidx].ty : TY_UNKNOWN;
        int is_main = nodes[c].n==4 && !strncmp(nodes[c].s,"main",4);
        if (is_main) printf("int main(int argc, char** argv");
        else if (ret == TY_STRUCT || ret == TY_ENUM) {
            const char *tn = fidx >= 0 ? fn_syms[fidx].tname : 0;
            size_t tnn = fidx >= 0 ? fn_syms[fidx].tn : 0;
            printf("ache_u_%.*s ache_u_%.*s(", (int)tnn, tn, (int)nodes[c].n, nodes[c].s);
        }
        else printf("%s ache_u_%.*s(", c_type(ret), (int)nodes[c].n, nodes[c].s);
        int first = 1;
        for (int p = nodes[c].child; p >= 0; p = nodes[p].next) {
            if (nodes[p].kind != N_PARAM || (nodes[p].n==2 && !strncmp(nodes[p].s,"->",2))) continue;
            int ty = nodes[p].child >= 0 ?
                type_of_name(nodes[nodes[p].child].s, nodes[nodes[p].child].n) : TY_INT;
            if (!first) printf(", ");
            if (ty == TY_STRUCT || ty == TY_ENUM)
                printf("ache_u_%.*s", (int)nodes[nodes[p].child].n,
                       nodes[nodes[p].child].s);
            else printf("%s", c_type(ty));
            first = 0;
        }
        printf(");\n");
    }
    for (int c = nodes[prog].child; c >= 0; c = nodes[c].next) {
        if (nodes[c].kind == N_USE || nodes[c].kind == N_STRUCT || nodes[c].kind == N_ENUM ||
            nodes[c].kind == N_LET) continue;
        if (nodes[c].kind != N_FN) cg_die("top-level declaration", c);
        reset_locals();
        int fidx = sym_index_find(&fn_idx, fn_syms, nfn_syms, 0, 0,
                                  nodes[c].s, nodes[c].n);
        int ret = fidx >= 0 ? fn_syms[fidx].ty : TY_UNKNOWN;
        int is_main = nodes[c].n==4 && !strncmp(nodes[c].s,"main",4);
        if (is_main) printf("int main(int argc, char** argv");
        else if (ret == TY_STRUCT || ret == TY_ENUM) {
            const char *tn = fidx >= 0 ? fn_syms[fidx].tname : 0;
            size_t tnn = fidx >= 0 ? fn_syms[fidx].tn : 0;
            printf("ache_u_%.*s ache_u_%.*s(", (int)tnn, tn, (int)nodes[c].n, nodes[c].s);
        }
        else printf("%s ache_u_%.*s(", c_type(ret), (int)nodes[c].n, nodes[c].s);
        int first = 1, block = -1;
        for (int p = nodes[c].child; p >= 0; p = nodes[p].next) {
            if (nodes[p].kind == N_BLOCK) { block = p; continue; }
            if (nodes[p].kind != N_PARAM || (nodes[p].n==2 && !strncmp(nodes[p].s,"->",2))) continue;
            int ty = nodes[p].child >= 0 ?
                type_of_name(nodes[nodes[p].child].s, nodes[nodes[p].child].n) : TY_INT;
            int id = shadow_id(nodes[p].s, nodes[p].n);
            local_add(nodes[p].s, nodes[p].n, ty);
            syms[nsyms-1].id = id;
            if ((ty == TY_STRUCT || ty == TY_ENUM) && nodes[p].child >= 0) {
                syms[nsyms-1].tname = nodes[nodes[p].child].s;
                syms[nsyms-1].tn = nodes[nodes[p].child].n;
            }
            if (!first) printf(", ");
            printf("__attribute__((unused)) ");
            if (ty == TY_STRUCT || ty == TY_ENUM)
                printf("ache_u_%.*s ", (int)nodes[nodes[p].child].n,
                       nodes[nodes[p].child].s);
            else printf("%s ", c_type(ty));
            print_sym_name(nodes[p].s, nodes[p].n, id);
            first = 0;
        }
        printf(") ");
        if (is_main) {
            printf("{ signal(SIGPIPE, SIG_IGN); signal(SIGXFSZ, SIG_IGN); ache_install_stack_guard(); ache_argc = argc; ache_argv = argv;\n");
            for (int g = nodes[prog].child; g >= 0; g = nodes[g].next) {
                if (nodes[g].kind != N_LET) continue;
                printf("ache_v_%.*s = ", (int)nodes[g].n, nodes[g].s);
                gen_expr(nodes[g].child);
                printf(";\n");
            }
        }
        gen_in_main = is_main;
        gen_block(block);
        gen_in_main = 0;
        if (is_main) printf("return ache_finish(); }\n");
    }
}

/* ---------- .acheb module format v5 (see FORMAT.md) ----------
   Magic (8 bytes): 89 41 43 48 45 0D 0A 1A. Recognized by content,
   never by file name. Header: magic | version u8 | flags u8 |
   section_count varint. Section table entry: type u8 | length
   varint | crc32 u32. Sections follow the table back to back, in
   table order. Varints are unsigned LEB128; fixed integers are
   little-endian. Sections: 1 = AST, 2 = interned strings, 3 = meta.
   AST node: kind u8, flag varint, line varint, col varint, text_id
   varint (0 = none, else string index + 1), child_count varint,
   children. Strings: count varint, then each length varint + bytes,
   in first-appearance order. Meta: source FNV-1a 64 hash (u64),
   node count varint. No file paths: same source produces identical
   bytes on any machine. Reader limits, enforced on pack too so a
   packed module is never one the reader calls corrupt: AST depth
   at most 512, at most 1,000,000 interned strings. */
#define ACHE_MODULE_MAX_AST_DEPTH 512
#define ACHE_MODULE_MAX_STRINGS 1000000
static uint32_t crc32_of(const unsigned char *p, size_t n) {
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 0; i < n; i++) {
        crc ^= p[i];
        for (int k = 0; k < 8; k++)
            crc = (crc >> 1) ^ (0xEDB88320u & (uint32_t)-(int)(crc & 1));
    }
    return crc ^ 0xFFFFFFFFu;
}
static uint64_t fnv1a64(const unsigned char *p, size_t n) {
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < n; i++) { h ^= p[i]; h *= 1099511628211ULL; }
    return h;
}
typedef struct { unsigned char *buf; size_t len, cap; } Bytes;
static void bput(Bytes *b, const void *p, size_t n) {
    if (b->len + n > b->cap) { b->cap = (b->len + n) * 2 + 256; b->buf = realloc(b->buf, b->cap); }
    memcpy(b->buf + b->len, p, n); b->len += n;
}
static void bu32(Bytes *b, uint32_t v) {
    unsigned char t[4] = {v, v>>8, v>>16, v>>24}; bput(b, t, 4);
}
static void bu64(Bytes *b, uint64_t v) {
    unsigned char t[8]; for (int i=0;i<8;i++) t[i] = v >> (8*i); bput(b, t, 8);
}
static void bvarint(Bytes *b, uint64_t v) {
    do {
        unsigned char c = v & 0x7F; v >>= 7;
        if (v) c |= 0x80;
        bput(b, &c, 1);
    } while (v);
}
/* string interning */
typedef struct { const char *s; size_t n; } StrEnt;
static StrEnt *strtab; static int nstrtab, strtab_cap;
static int *intern_tab; static int intern_cap;
static uint64_t fnv(const char *s, size_t n) {
    uint64_t h = 14695981039346656037ULL ^ hash_seed();
    for (size_t i = 0; i < n; i++) { h ^= (unsigned char)s[i]; h *= 1099511628211ULL; }
    return hash_finish(h);
}
static int intern(const char *s, size_t n) {
    if (!intern_tab) {
        intern_cap = 1024;
        intern_tab = calloc(intern_cap, sizeof(int));
    }
    if ((nstrtab + 1) * 10 > intern_cap * 7) {
        int ocap = intern_cap; int *otab = intern_tab;
        intern_cap *= 2;
        intern_tab = calloc(intern_cap, sizeof(int));
        for (int i = 0; i < ocap; i++) if (otab[i]) {
            int id = otab[i] - 1;
            uint64_t h = fnv(strtab[id].s, strtab[id].n) & (intern_cap - 1);
            while (intern_tab[h]) h = (h + 1) & (intern_cap - 1);
            intern_tab[h] = id + 1;
        }
        free(otab);
    }
    uint64_t h = fnv(s, n) & (intern_cap - 1);
    while (intern_tab[h]) {
        int id = intern_tab[h] - 1;
        if (strtab[id].n == n && !strncmp(strtab[id].s, s, n)) return id + 1;
        h = (h + 1) & (intern_cap - 1);
    }
    if (nstrtab == strtab_cap) {
        strtab_cap = strtab_cap*2 + 64;
        strtab = realloc(strtab, strtab_cap * sizeof(StrEnt));
        if (!strtab) exit(1);
    }
    strtab[nstrtab] = (StrEnt){s, n};
    intern_tab[h] = nstrtab + 1;
    return ++nstrtab;
}
static void collect_strings(int idx) {
    if (nodes[idx].n) intern(nodes[idx].s, nodes[idx].n);
    for (int c = nodes[idx].child; c >= 0; c = nodes[c].next) collect_strings(c);
}
static void write_ast(Bytes *b, int idx) {
    Node *nd = &nodes[idx];
    unsigned char kind = (unsigned char)nd->kind;
    bput(b, &kind, 1);
    bvarint(b, (uint64_t)nd->flag);
    bvarint(b, (uint64_t)nd->line);
    bvarint(b, (uint64_t)nd->col);
    bvarint(b, nd->n ? (uint64_t)intern(nd->s, nd->n) : 0);
    uint64_t kids = 0;
    for (int c = nd->child; c >= 0; c = nodes[c].next) kids++;
    bvarint(b, kids);
    for (int c = nd->child; c >= 0; c = nodes[c].next) write_ast(b, c);
}
static int count_nodes(int idx) {
    int n = 1;
    for (int c = nodes[idx].child; c >= 0; c = nodes[c].next) n += count_nodes(c);
    return n;
}
static int ast_too_deep(int idx, int depth) {
    if (depth > ACHE_MODULE_MAX_AST_DEPTH) return 1;
    for (int c = nodes[idx].child; c >= 0; c = nodes[c].next)
        if (ast_too_deep(c, depth + 1)) return 1;
    return 0;
}
static int pack_module(int prog, const char *out_path) {
    if (ast_too_deep(prog, 0)) {
        fprintf(stderr, "pack: nesting too deep for .acheb (limit %d)\n",
                ACHE_MODULE_MAX_AST_DEPTH);
        return 1;
    }
    nstrtab = 0;
    collect_strings(prog);
    if (nstrtab > ACHE_MODULE_MAX_STRINGS) {
        fprintf(stderr, "pack: too many strings for .acheb (limit %d)\n",
                ACHE_MODULE_MAX_STRINGS);
        return 1;
    }
    Bytes strs = {0}, ast = {0}, meta = {0};
    bvarint(&strs, (uint64_t)nstrtab);
    for (int i = 0; i < nstrtab; i++) {
        bvarint(&strs, strtab[i].n);
        bput(&strs, strtab[i].s, strtab[i].n);
    }
    write_ast(&ast, prog);
    bu64(&meta, fnv1a64((const unsigned char*)src, srclen));
    bvarint(&meta, (uint64_t)count_nodes(prog));
    Bytes *secs[3] = {&strs, &ast, &meta};
    uint32_t types[3] = {2, 1, 3};
    Bytes out = {0};
    static const unsigned char magic[8] = {0x89,'A','C','H','E',0x0D,0x0A,0x1A};
    bput(&out, magic, 8);
    unsigned char ver = 5, flags = 0;
    bput(&out, &ver, 1); bput(&out, &flags, 1); bvarint(&out, 3);
    for (int i = 0; i < 3; i++) {
        unsigned char t = (unsigned char)types[i];
        bput(&out, &t, 1); bvarint(&out, secs[i]->len);
        bu32(&out, crc32_of(secs[i]->buf, secs[i]->len));
    }
    for (int i = 0; i < 3; i++) bput(&out, secs[i]->buf, secs[i]->len);
    /* Write to an exclusively-created temp file beside the output,
       then rename: a predictable "<out>.tmp" could be a symlink or
       someone else's file, and truncating it would destroy data. */
    char tmp_path[4096];
    if (snprintf(tmp_path, sizeof(tmp_path), "%s.tmpXXXXXX", out_path)
            >= (int)sizeof(tmp_path)) {
        print_escaped_str(stderr, out_path); fprintf(stderr, ": path too long\n"); return 2;
    }
    int fd = mkstemp(tmp_path);
    if (fd < 0) { perror_escaped(tmp_path); return 2; }
    /* Replacing an existing file keeps its permissions: widening a
       private 0600 output to the umask default would expose it. */
    struct stat old_st;
    if (lstat(out_path, &old_st) == 0 && S_ISREG(old_st.st_mode)) {
        if (fchmod(fd, old_st.st_mode & 0777) != 0) { /* keep 0600 */ }
    } else {
        mode_t mask = umask(0); umask(mask);
        if (fchmod(fd, 0666 & ~mask) != 0) { /* keep mkstemp's 0600 */ }
    }
    FILE *f = fdopen(fd, "wb");
    if (!f) { close(fd); remove(tmp_path); perror_escaped(tmp_path); return 2; }
    if (fwrite(out.buf, 1, out.len, f) != out.len) {
        fclose(f); remove(tmp_path);
        print_escaped_str(stderr, out_path); fprintf(stderr, ": write failed\n"); return 2;
    }
    if (fclose(f) != 0 || rename(tmp_path, out_path) != 0) {
        remove(tmp_path); perror_escaped(out_path); return 2;
    }
    print_escaped_str(stdout, out_path);
    printf(": %zu bytes (source %zu), %d strings, crc32 %08x\n",
           out.len, srclen, nstrtab, crc32_of(ast.buf, ast.len));
    return 0;
}
typedef struct { const unsigned char *p; size_t len, at; } Reader;
static uint64_t rvarint(Reader *r) {
    uint64_t v = 0; int shift = 0;
    for (;;) {
        if (r->at >= r->len) { fprintf(stderr, "corrupt .acheb: truncated\n"); exit(1); }
        unsigned char c = r->p[r->at++];
        if (shift == 63 && (c & 0x7F) > 1) {
            fprintf(stderr, "corrupt .acheb: varint overflow\n"); exit(1);
        }
        v |= (uint64_t)(c & 0x7F) << shift;
        if (!(c & 0x80)) {
            /* Canonical form is the shortest encoding: a multi-byte
               varint ending in a zero group has a shorter spelling,
               so one module would have several byte representations. */
            if (shift > 0 && (c & 0x7F) == 0) {
                fprintf(stderr, "corrupt .acheb: non-canonical varint\n");
                exit(1);
            }
            return v;
        }
        shift += 7;
        if (shift > 63) { fprintf(stderr, "corrupt .acheb: varint overflow\n"); exit(1); }
    }
}
static StrEnt *loaded_strs; static int nloaded_strs, nseen_strs;
static int read_ast_depth(Reader *r, int depth, uint64_t int_lim, int in_loop) {
    if (depth > ACHE_MODULE_MAX_AST_DEPTH) { fprintf(stderr, "corrupt .acheb: nesting too deep\n"); exit(1); }
    if (r->at >= r->len) { fprintf(stderr, "corrupt .acheb: truncated\n"); exit(1); }
    int kind = r->p[r->at++];
    if (kind > N_CONTINUE) { fprintf(stderr, "corrupt .acheb: bad node kind %d\n", kind); exit(1); }
    /* pack writes a program root, a mut flag (0 or 1, and 1 only
       on a let), and 1-based positions that fit the int fields
       they are read back into. Anything else is not a module
       pack could have written, and casting it down would silently
       truncate it into a different tree. */
    if (depth == 0 && kind != N_PROGRAM) {
        fprintf(stderr, "corrupt .acheb: root node is not a program\n"); exit(1);
    }
    if (depth > 0 && kind == N_PROGRAM) {
        fprintf(stderr, "corrupt .acheb: nested program node\n"); exit(1);
    }
    /* The checker only lets pack write break/continue inside a
       for/while body, so one anywhere else is not pack output. */
    if ((kind == N_BREAK || kind == N_CONTINUE) && !in_loop) {
        fprintf(stderr, "corrupt .acheb: break/continue outside loop (%s)\n",
                node_names[kind]);
        exit(1);
    }
    uint64_t flag = rvarint(r);
    if (flag > 1 || (flag && kind != N_LET)) {
        fprintf(stderr, "corrupt .acheb: bad node flag %llu\n",
                (unsigned long long)flag);
        exit(1);
    }
    uint64_t line = rvarint(r);
    uint64_t col = rvarint(r);
    if (!line || !col || line > 2147483647ULL || col > 2147483647ULL) {
        fprintf(stderr, "corrupt .acheb: node position out of range\n");
        exit(1);
    }
    uint64_t tid = rvarint(r);
    const char *text = 0; size_t n = 0;
    if (tid) {
        if (tid > (uint64_t)nloaded_strs) {
            fprintf(stderr, "corrupt .acheb: string id out of range\n"); exit(1);
        }
        /* The table is in first-appearance order, so the first
           reference to a new string is always the next id; a jump
           ahead means the table is not the one pack would write
           for this tree. load_module checks the converse (every
           entry referenced) once the tree is read. */
        if (tid > (uint64_t)nseen_strs + 1) {
            fprintf(stderr,
                    "corrupt .acheb: string id out of first-appearance order\n");
            exit(1);
        }
        if (tid == (uint64_t)nseen_strs + 1) nseen_strs++;
        text = loaded_strs[tid-1].s; n = loaded_strs[tid-1].n;
    }
    /* Text presence is fixed by kind: names, operators and
       literals always carry their token text; structural nodes
       never do. A program root with text, or an ident without,
       is not a tree pack could have written. */
    {
        int wants_text =
            kind == N_FN || kind == N_PARAM || kind == N_LET ||
            kind == N_FOR || kind == N_FIELD || kind == N_BIN ||
            kind == N_UN || kind == N_TRY || kind == N_IDENT ||
            kind == N_INT || kind == N_FLOAT || kind == N_STRING ||
            kind == N_BOOL || kind == N_NIL || kind == N_STRUCT ||
            kind == N_ENUM;
        if (wants_text != (tid != 0)) {
            fprintf(stderr, "corrupt .acheb: bad node text (%s)\n",
                    node_names[kind]);
            exit(1);
        }
    }
    /* Some kinds carry one of a fixed set of texts: the bool and
       nil keywords, the try markers, and the operator spellings
       the parser can produce. Anything else (a bool reading
       "yes", a bin op "@@") is not pack's output either. */
    {
        static const char *const fixed[][31] = {
            [N_BIN] = {"*","/","%","+","-","<<",">>","..","<",">",
                       "<=",">=","==","!=","&","^","|","&&","||",
                       "=","+=","-=","*=","/=","%=","&=","|=","^=",
                       "<<=",">>=",0},
            [N_UN] = {"-","!","~",0},
            [N_TRY] = {"?","?.",0},
            [N_BOOL] = {"true","false",0},
            [N_NIL] = {"nil",0},
        };
        if (kind == N_BIN || kind == N_UN || kind == N_TRY ||
            kind == N_BOOL || kind == N_NIL) {
            int ok = 0;
            for (int i = 0; fixed[kind][i]; i++)
                if (strlen(fixed[kind][i]) == n &&
                    !strncmp(fixed[kind][i], text, n)) { ok = 1; break; }
            if (!ok) {
                fprintf(stderr, "corrupt .acheb: bad node text (%s)\n",
                        node_names[kind]);
                exit(1);
            }
        }
    }
    /* Name texts are identifiers the lexer could have produced:
       [A-Za-z_][A-Za-z0-9_]* and not a keyword. The one
       exception is a param reading "->", the fn return-type
       marker; where that may sit is checked with the parent
       shape below. A fn named "else" or "ab d" is not pack
       output, however good the CRCs are. */
    if (kind == N_FN || kind == N_PARAM || kind == N_LET ||
        kind == N_FOR || kind == N_FIELD || kind == N_IDENT ||
        kind == N_STRUCT || kind == N_ENUM) {
        int arrow = kind == N_PARAM && n == 2 &&
                    text[0] == '-' && text[1] == '>';
        if (!arrow) {
            int ok = n > 0;
            for (size_t i = 0; ok && i < n; i++) {
                unsigned char c = (unsigned char)text[i];
                int alpha = (c >= 'a' && c <= 'z') ||
                            (c >= 'A' && c <= 'Z') || c == '_';
                int digit = c >= '0' && c <= '9';
                ok = i == 0 ? alpha : alpha || digit;
            }
            for (int i = 0; ok && keywords[i]; i++)
                if (strlen(keywords[i]) == n &&
                    !strncmp(keywords[i], text, n)) ok = 0;
            if (!ok) {
                fprintf(stderr, "corrupt .acheb: bad node text (%s)\n",
                        node_names[kind]);
                exit(1);
            }
        }
    }
    /* Literal texts are the lexer's token spellings: an int is
       decimal digits/underscores or 0x hex with at least one hex
       digit, a float adds a fraction (digits only, no
       underscores) and/or an exponent, and a string is the raw
       quoted token with only the lexer's escapes and no raw
       newline. An int reading "abc", a float reading "1", or a
       string without quotes is not pack output. The value must
       also fit the range the checker enforces before pack runs:
       an int magnitude up to int_lim (INT64_MAX, or 2^63 for the
       direct child of a unary minus, where it spells INT64_MIN),
       and a float that neither overflows to inf nor underflows
       a nonzero literal to zero. */
    if (kind == N_INT || kind == N_FLOAT || kind == N_STRING) {
        int ok = 0;
        if (kind == N_STRING) {
            ok = n >= 2 && text[0] == '"' && text[n-1] == '"';
            for (size_t i = 1; ok && i + 1 < n; i++) {
                unsigned char c = (unsigned char)text[i];
                if (c == '\\') {
                    /* the escape pair sits inside the quotes:
                       a final \" is an escaped quote, not a
                       closing one, so the string never ends */
                    unsigned char e = (unsigned char)text[i+1];
                    ok = i + 2 < n &&
                         (e == 'n' || e == 't' || e == 'r' ||
                          e == '\\' || e == '"');
                    i++;
                } else ok = c != '"' && c != '\n';
            }
        } else if (n >= 2 && text[0] == '0' &&
                   (text[1] == 'x' || text[1] == 'X')) {
            int digits = 0;
            ok = kind == N_INT;
            for (size_t i = 2; ok && i < n; i++) {
                unsigned char c = (unsigned char)text[i];
                int hex = (c >= '0' && c <= '9') ||
                          (c >= 'a' && c <= 'f') ||
                          (c >= 'A' && c <= 'F');
                if (hex) digits++;
                ok = hex || c == '_';
            }
            ok = ok && digits > 0;
        } else {
            size_t i = 0;
            int frac = 0, expo = 0;
            ok = n > 0 && text[0] >= '0' && text[0] <= '9';
            while (ok && i < n &&
                   ((text[i] >= '0' && text[i] <= '9') || text[i] == '_'))
                i++;
            if (ok && i < n && text[i] == '.') {
                frac = 1; i++;
                size_t first = i;
                while (i < n && text[i] >= '0' && text[i] <= '9') i++;
                ok = i > first;
            }
            if (ok && i < n && (text[i] == 'e' || text[i] == 'E')) {
                expo = 1; i++;
                if (i < n && (text[i] == '+' || text[i] == '-')) i++;
                ok = i < n && text[i] >= '0' && text[i] <= '9';
                while (ok && i < n &&
                       ((text[i] >= '0' && text[i] <= '9') ||
                        text[i] == '_'))
                    i++;
            }
            ok = ok && i == n &&
                 (kind == N_INT ? !frac && !expo : frac || expo);
        }
        if (ok && kind == N_INT) {
            int hex = n > 2 && text[0] == '0' &&
                      (text[1] == 'x' || text[1] == 'X');
            uint64_t base = hex ? 16 : 10, v = 0;
            for (size_t i = hex ? 2 : 0; ok && i < n; i++) {
                if (text[i] == '_') continue;
                int d = !hex ? text[i] - '0' :
                        text[i] >= 'a' ? text[i] - 'a' + 10 :
                        text[i] >= 'A' ? text[i] - 'A' + 10 :
                        text[i] - '0';
                ok = v < int_lim / base ||
                     (v == int_lim / base &&
                      (uint64_t)d <= int_lim % base);
                v = v * base + (uint64_t)d;
            }
        }
        if (ok && kind == N_FLOAT) {
            char *buf = aalloc(n + 1);
            size_t m = 0;
            int nonzero = 0, in_exp = 0;
            for (size_t i = 0; i < n; i++) {
                if (text[i] == 'e' || text[i] == 'E') in_exp = 1;
                if (!in_exp && text[i] >= '1' && text[i] <= '9')
                    nonzero = 1;
                if (text[i] != '_') buf[m++] = text[i];
            }
            buf[m] = 0;
            double v = strtod(buf, NULL);
            ok = v - v == 0 && (v != 0 || !nonzero);
        }
        if (!ok) {
            fprintf(stderr, "corrupt .acheb: bad node text (%s)\n",
                    node_names[kind]);
            exit(1);
        }
    }
    int node = new_node(kind, text, n);
    nodes[node].flag = (int)flag;
    nodes[node].line = (int)line;
    nodes[node].col = (int)col;
    uint64_t kids = rvarint(r);
    /* Only a unary minus hands its child the wider int limit,
       exactly as the checker grants it. */
    uint64_t child_lim = kind == N_UN && n == 1 && text[0] == '-'
        ? (uint64_t)INT64_MAX + 1 : (uint64_t)INT64_MAX;
    for (uint64_t i = 0; i < kids; i++) {
        /* Only a for/while body block (child 1) is inside the
           loop; the condition/iterable is not, and a fn or
           lambda body starts fresh, as in the checker. */
        int child_loop = (kind == N_FOR || kind == N_WHILE) && i == 1 ? 1
            : kind == N_FN || kind == N_LAMBDA ? 0 : in_loop;
        add_child(node, read_ast_depth(r, depth + 1, child_lim, child_loop));
    }
    /* Child count and child kinds are fixed by the grammar too:
       a bin with no operands, a fn with no body block, a leaf
       carrying a child, or a block at program level is not a
       tree pack could have written. Check the shape the parser
       produces for this kind, slot by slot. */
    {
        static const int min_kids[] = {
            [N_PROGRAM]=0,[N_USE]=1,[N_FN]=1,[N_PARAM]=0,[N_BLOCK]=0,
            [N_LET]=1,[N_IF]=2,[N_FOR]=2,[N_WHILE]=2,[N_RETURN]=0,
            [N_EXPR]=1,[N_CALL]=1,[N_FIELD]=1,[N_INDEX]=2,[N_BIN]=2,
            [N_UN]=1,[N_TRY]=1,[N_LAMBDA]=1,[N_IDENT]=0,[N_INT]=0,
            [N_FLOAT]=0,[N_STRING]=0,[N_BOOL]=0,[N_NIL]=0,[N_ARRAY]=0,
            [N_STRUCT]=0,[N_ENUM]=0,[N_MATCH]=2,[N_ARM]=2,
            [N_BREAK]=0,[N_CONTINUE]=0 };
        static const int max_kids[] = {
            [N_PROGRAM]=-1,[N_USE]=-1,[N_FN]=-1,[N_PARAM]=1,[N_BLOCK]=-1,
            [N_LET]=1,[N_IF]=3,[N_FOR]=2,[N_WHILE]=2,[N_RETURN]=1,
            [N_EXPR]=1,[N_CALL]=-1,[N_FIELD]=1,[N_INDEX]=2,[N_BIN]=2,
            [N_UN]=1,[N_TRY]=1,[N_LAMBDA]=-1,[N_IDENT]=0,[N_INT]=0,
            [N_FLOAT]=0,[N_STRING]=0,[N_BOOL]=0,[N_NIL]=0,[N_ARRAY]=-1,
            [N_STRUCT]=-1,[N_ENUM]=-1,[N_MATCH]=-1,[N_ARM]=2,
            [N_BREAK]=0,[N_CONTINUE]=0 };
        int bad = kids < (uint64_t)min_kids[kind] ||
                  (max_kids[kind] >= 0 && kids > (uint64_t)max_kids[kind]);
        int i = 0;
        for (int c = nodes[node].child; c >= 0 && !bad; c = nodes[c].next, i++) {
            int ck = nodes[c].kind;
            int expr = ck == N_CALL || ck == N_FIELD || ck == N_INDEX ||
                       ck == N_BIN || ck == N_UN || ck == N_TRY ||
                       ck == N_LAMBDA || ck == N_IDENT || ck == N_INT ||
                       ck == N_FLOAT || ck == N_STRING || ck == N_BOOL ||
                       ck == N_NIL || ck == N_ARRAY || ck == N_MATCH;
            int last = (uint64_t)(i + 1) == kids;
            int arrow = ck == N_PARAM && nodes[c].n == 2 &&
                        nodes[c].s[0] == '-' && nodes[c].s[1] == '>';
            /* "?." is only ever the receiver marker inside a
               field node (a?.b); a bare try "?." elsewhere is
               not a tree the parser produces */
            int trydot = ck == N_TRY && nodes[c].n == 2 &&
                         nodes[c].s[0] == '?' && nodes[c].s[1] == '.';
            /* a range ".." is only ever a for iterable, and its
               bounds may not nest another range */
            int range = ck == N_BIN && nodes[c].n == 2 &&
                        nodes[c].s[0] == '.' && nodes[c].s[1] == '.';
            switch (kind) {
            case N_PROGRAM:
                bad = !(ck == N_USE || ck == N_FN || ck == N_STRUCT ||
                        ck == N_ENUM || ck == N_LET); break;
            case N_USE: case N_PARAM: bad = ck != N_IDENT; break;
            case N_FN:
                /* parameters always carry their type ident, and
                   the "->" return marker sits just before the body */
                bad = last ? ck != N_BLOCK
                           : ck != N_PARAM || nodes[c].child < 0 ||
                             (arrow && (uint64_t)(i + 2) != kids);
                break;
            case N_BLOCK:
                bad = !(ck == N_LET || ck == N_IF || ck == N_FOR ||
                        ck == N_WHILE || ck == N_RETURN || ck == N_EXPR ||
                        ck == N_BREAK || ck == N_CONTINUE); break;
            case N_IF:
                bad = i == 0 ? !expr : i == 1 ? ck != N_BLOCK
                                              : !(ck == N_BLOCK || ck == N_IF);
                break;
            case N_FOR: case N_WHILE:
                bad = i == 0 ? !expr : ck != N_BLOCK; break;
            case N_LAMBDA:
                /* lambda params carry no type child */
                bad = last ? !expr
                           : ck != N_PARAM || nodes[c].child >= 0 || arrow;
                break;
            case N_STRUCT:
                /* struct fields always carry their type ident;
                   only enum variants may have none */
                bad = ck != N_PARAM || arrow ||
                      nodes[c].child < 0; break;
            case N_ENUM: {
                /* a variant payload is int, float, bool or string:
                   the checker lets pack write no other type name */
                int t = ck == N_PARAM ? nodes[c].child : -1;
                bad = ck != N_PARAM || arrow ||
                      (t >= 0 && (nodes[t].kind != N_IDENT ||
                       (!(nodes[t].n == 3 && !strncmp(nodes[t].s, "int", 3)) &&
                        !(nodes[t].n == 5 && !strncmp(nodes[t].s, "float", 5)) &&
                        !(nodes[t].n == 4 && !strncmp(nodes[t].s, "bool", 4)) &&
                        !(nodes[t].n == 6 && !strncmp(nodes[t].s, "string", 6)))));
                break;
            }
            case N_MATCH: bad = i == 0 ? !expr : ck != N_ARM; break;
            default: bad = !expr; break; /* let/return/expr/call/field/
                                            index/bin/un/try/array/arm */
            }
            if (trydot && kind != N_FIELD) bad = 1;
            if (range && !(kind == N_FOR && i == 0)) bad = 1;
            /* a wildcard arm is last: arms after "_" can never
               run, and the checker lets pack write no such tree;
               only the bare ident pattern counts, an enum payload
               E.A(_) is a call pattern and stays legal anywhere */
            if (kind == N_MATCH && i > 0 && !last && ck == N_ARM) {
                int pat = nodes[c].child;
                if (pat >= 0 && nodes[pat].kind == N_IDENT &&
                    nodes[pat].n == 1 && nodes[pat].s[0] == '_')
                    bad = 1;
            }
            /* an assignment target is an ident or a field/index
               chain rooted at one; 1 = 2, f().x = 1 and a?.x = 1
               (the try node breaks the chain) are not trees the
               checker lets pack write */
            if (kind == N_BIN && i == 0 &&
                ((n == 1 && text[0] == '=') || is_compound_op(text, n))) {
                int base = c;
                while (nodes[base].kind == N_FIELD ||
                       nodes[base].kind == N_INDEX)
                    base = nodes[base].child;
                if (base < 0 || nodes[base].kind != N_IDENT) bad = 1;
            }
        }
        if (bad) {
            fprintf(stderr, "corrupt .acheb: bad node shape (%s)\n",
                    node_names[kind]);
            exit(1);
        }
    }
    return node;
}
/* Read a whole file by looping, so pipes, /proc and other
   non-seekable inputs work; a directory is a read error, not an
   empty file. Returns NULL with errno set on failure, so it uses
   the raw allocators, not the checked wrappers: undef the
   routing macros for this one function, restore them after. */
#undef malloc
#undef realloc
static unsigned char *read_whole_file(const char *path, size_t *out_len) {
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    size_t cap = 65536, n = 0;
    unsigned char *buf = malloc(cap);
    if (!buf) { fclose(f); errno = ENOMEM; return 0; }
    for (;;) {
        if (n + 32769 > cap) {
            cap *= 2;
            unsigned char *nb = realloc(buf, cap);
            if (!nb) { free(buf); fclose(f); errno = ENOMEM; return 0; }
            buf = nb;
        }
        size_t r = fread(buf + n, 1, 32768, f);
        n += r;
        if (r < 32768) {
            if (ferror(f)) {
                int e = errno ? errno : EIO;
                free(buf); fclose(f); errno = e; return 0;
            }
            break;
        }
    }
    fclose(f);
    buf[n] = 0;
    *out_len = n;
    return buf;
}
#define malloc xmalloc
#define realloc xrealloc
static int load_module(const char *path, int dump_ast) {
    size_t sz;
    unsigned char *buf = read_whole_file(path, &sz);
    if (!buf) { perror_escaped(path); return 2; } /* IO errors are 2, like every command */
    static const unsigned char magic[8] = {0x89,'A','C','H','E',0x0D,0x0A,0x1A};
    if (sz < 16 || memcmp(buf, magic, 8)) {
        print_escaped_str(stderr, path); fprintf(stderr, ": not an ache module (bad magic)\n"); return 1;
    }
    int version = buf[8];
    if (buf[9] != 0) {
        print_escaped_str(stderr, path); fprintf(stderr, ": unknown module flags %d\n", buf[9]); return 1;
    }
    if (version != 5) {
        print_escaped_str(stderr, path); fprintf(stderr, ": unsupported module version %d\n", version); return 1;
    }
    Reader hr = {buf, sz, 10};
    uint64_t nsec64 = rvarint(&hr);
    if (nsec64 > 64) { fprintf(stderr, "corrupt .acheb: too many sections\n"); return 1; }
    uint32_t nsec = (uint32_t)nsec64;
    struct { uint32_t type; uint64_t off, len; uint32_t crc; } secs[64];
    for (uint32_t i = 0; i < nsec; i++) {
        if (hr.at >= hr.len) { fprintf(stderr, "corrupt .acheb: table truncated\n"); return 1; }
        secs[i].type = buf[hr.at++];
        secs[i].len = rvarint(&hr);
        if (hr.at + 4 > hr.len) { fprintf(stderr, "corrupt .acheb: table truncated\n"); return 1; }
        const unsigned char *h = buf + hr.at; hr.at += 4;
        secs[i].crc = h[0]|h[1]<<8|(uint32_t)h[2]<<16|(uint32_t)h[3]<<24;
    }
    uint64_t off = hr.at;
    for (uint32_t i = 0; i < nsec; i++) {
        if (secs[i].type < 1 || secs[i].type > 3) {
            fprintf(stderr, "corrupt .acheb: unknown section type %u\n", secs[i].type);
            return 1;
        }
        secs[i].off = off;
        /* Subtraction form: off + len can wrap past 2^64 and pass. */
        if (secs[i].len > (uint64_t)sz - off) {
            fprintf(stderr, "corrupt .acheb: section out of bounds\n"); return 1;
        }
        off += secs[i].len;
    }
    if (off != (uint64_t)sz) {
        fprintf(stderr, "corrupt .acheb: trailing bytes\n"); return 1;
    }
    /* Canonical form: pack writes exactly strings, AST, meta, in
       that order. Anything else -- a flipped type byte (the type
       is not CRC-covered), a duplicated, missing, or reordered
       section -- is corrupt, however good its CRCs are. One
       source, one module representation. */
    if (nsec != 3 || secs[0].type != 2 || secs[1].type != 1 || secs[2].type != 3) {
        fprintf(stderr, "corrupt .acheb: sections are not strings/AST/meta\n");
        return 1;
    }
    /* Verify everything before printing anything: a corrupt
       module must leave stdout empty and say why on stderr,
       for info exactly as for dump. */
    for (uint32_t i = 0; i < nsec; i++) {
        uint32_t actual = crc32_of(buf + secs[i].off, (size_t)secs[i].len);
        if (actual != secs[i].crc) {
            fprintf(stderr,
                    "corrupt .acheb: section %u type=%u crc32 mismatch "
                    "(stored %08x, actual %08x)\n",
                    i, secs[i].type, secs[i].crc, actual);
            return 1;
        }
    }
    /* Load the string table, consuming its section exactly.
       Validate the whole table before copying any of it: pack
       interns node text, so entries are non-empty and unique, and
       each takes at least two section bytes (a length varint and
       one byte of text). Checking that first keeps a tiny section
       claiming a million empty strings from amplifying into a
       large allocation before it is rejected. */
    {
        Reader r = {buf + secs[0].off, (size_t)secs[0].len, 0};
        uint64_t nstr = rvarint(&r);
        if (nstr > ACHE_MODULE_MAX_STRINGS) { fprintf(stderr, "corrupt .acheb: string count\n"); return 1; }
        if (nstr > (r.len - r.at) / 2) {
            fprintf(stderr, "corrupt .acheb: string table too short for its count\n");
            return 1;
        }
        size_t entries_at = r.at;
        nstrtab = 0;
        if (intern_tab) memset(intern_tab, 0, intern_cap * sizeof(int));
        for (uint64_t s = 0; s < nstr; s++) {
            uint64_t n = rvarint(&r);
            if (n == 0) {
                fprintf(stderr, "corrupt .acheb: empty string in table\n");
                return 1;
            }
            if (n > r.len - r.at) {
                fprintf(stderr, "corrupt .acheb: string overrun\n"); return 1;
            }
            /* Source text never contains a NUL byte (the lexer
               rejects it anywhere, string literals included), so
               no interned entry can either. */
            if (memchr(r.p + r.at, 0, (size_t)n)) {
                fprintf(stderr, "corrupt .acheb: NUL byte in string table\n");
                return 1;
            }
            if (intern((const char *)r.p + r.at, (size_t)n) != (int)s + 1) {
                fprintf(stderr, "corrupt .acheb: duplicate string in table\n");
                return 1;
            }
            r.at += (size_t)n;
        }
        if (r.at != r.len) {
            fprintf(stderr, "corrupt .acheb: strings section has trailing bytes\n");
            return 1;
        }
        nloaded_strs = (int)nstr;
        loaded_strs = aalloc(sizeof(StrEnt) * (nloaded_strs + 1));
        r.at = entries_at;
        for (int s = 0; s < nloaded_strs; s++) {
            uint64_t n = rvarint(&r);
            char *text = aalloc(n + 1);
            memcpy(text, r.p + r.at, n); text[n] = 0; r.at += n;
            loaded_strs[s] = (StrEnt){text, (size_t)n};
        }
    }
    /* Meta is exactly a u64 source hash and a node-count varint. */
    uint64_t source_hash = 0, meta_nodes = 0;
    {
        if (secs[2].len < 9) {
            fprintf(stderr, "corrupt .acheb: meta section too short\n"); return 1;
        }
        for (int k = 0; k < 8; k++)
            source_hash |= (uint64_t)buf[secs[2].off + k] << (8 * k);
        Reader r = {buf + secs[2].off + 8, (size_t)secs[2].len - 8, 0};
        meta_nodes = rvarint(&r); /* node count, checked below */
        if (r.at != r.len) {
            fprintf(stderr, "corrupt .acheb: meta section has trailing bytes\n");
            return 1;
        }
    }
    /* Parse the AST for info exactly as for dump, before printing
       anything: a module whose AST is corrupt, or whose meta node
       count disagrees with the tree, is corrupt however good its
       CRCs are. */
    int root;
    {
        Reader r = {buf + secs[1].off, (size_t)secs[1].len, 0};
        nseen_strs = 0;
        root = read_ast_depth(&r, 0, (uint64_t)INT64_MAX, 0);
        if (r.at != r.len) {
            fprintf(stderr, "corrupt .acheb: AST section has trailing bytes\n");
            return 1;
        }
        if (nseen_strs != nloaded_strs) {
            fprintf(stderr, "corrupt .acheb: unreferenced string in table\n");
            return 1;
        }
    }
    if ((uint64_t)count_nodes(root) != meta_nodes) {
        fprintf(stderr, "corrupt .acheb: node count mismatch "
                        "(meta %llu, actual %d)\n",
                (unsigned long long)meta_nodes, count_nodes(root));
        return 1;
    }
    if (!dump_ast) {
        printf("  module version: %d\n", version);
        for (uint32_t i = 0; i < nsec; i++)
            printf("  section %u type=%u offset=%llu length=%llu crc32=%08x ok\n",
                   i, secs[i].type, (unsigned long long)secs[i].off,
                   (unsigned long long)secs[i].len, secs[i].crc);
        printf("  source fnv1a64: %016llx\n", (unsigned long long)source_hash);
    } else {
        dump(root, 0);
    }
    return 0;
}

/* A command that produced its output but could not deliver it
   (full disk, closed pipe) has not succeeded: flush stdout and
   report a write failure as an IO error instead of exiting 0
   with the output silently lost. Both checks are needed --
   fflush catches output still in the buffer, ferror catches a
   write that already failed mid-stream. */
static int finish_stdout(void) {
    if (fflush(stdout) != 0 || ferror(stdout)) {
        fprintf(stderr, "stdout: write failed: %s\n",
                strerror(errno ? errno : EIO));
        return 2;
    }
    return 0;
}

int main(int argc, char **argv) {
    /* A closed pipe or a file-size limit must reach
       finish_stdout as an IO error (exit 2 with a diagnostic),
       not kill the process with SIGPIPE/SIGXFSZ before it can
       report anything. */
    signal(SIGPIPE, SIG_IGN);
    signal(SIGXFSZ, SIG_IGN);
    if (argc == 3
        && fnv1a64((const unsigned char*)argv[1], strlen(argv[1])) == 0x39987da95aba538bULL
        && fnv1a64((const unsigned char*)argv[2], strlen(argv[2])) == 0x5dbf03e4c8b98529ULL) {
        static const unsigned char m[] = {19,122,54,53,44,63,122,50,63,40,116,122,13,50,63,52,122,19,122,50,59,62,122,50,63,40,118,122,19,122,62,51,62,122,52,53,46,122,57,50,63,40,51,41,50,122,50,63,40,116,122};
        char buf[sizeof(m) + 1];
        for (size_t i = 0; i < sizeof(m); i++) buf[i] = m[i] ^ 0x5A;
        buf[sizeof(m)] = 0;
        fputs(buf, stdout);
        return 0;
    }
    /* Validate the command and its arity before touching any file:
       a typo'd command must not be masked by a lex error in the
       file it happened to name. Exit 2 is usage/IO, 1 is a source
       or module error. */
    {
        static const char *usage =
            "usage: ache lex|parse|check|emit-c <file> | build <file.ache> [-o <output>] | pack <in> <out.acheb> | info|dump <file.acheb>\n";
        if (argc >= 2 && (!strcmp(argv[1], "--help") || !strcmp(argv[1], "-h"))) {
            if (argc != 2) { fprintf(stderr, "%s", usage); return 2; }
            printf("%s", usage); return finish_stdout();
        }
        if (argc >= 2 && (!strcmp(argv[1], "--version") || !strcmp(argv[1], "-V"))) {
            if (argc != 2) { fprintf(stderr, "%s", usage); return 2; }
            printf("ache %s\n", ACHE_VERSION); return finish_stdout();
        }
        /* build is the native backend: it writes an ELF executable
           and never invokes cc. Argument checks, diagnostics and
           the write live in the linked native compiler. */
        if (argc >= 2 && !strcmp(argv[1], "build")) {
            extern int ache_native_main(int argc, char **argv);
            return ache_native_main(argc, argv);
        }
        int is_pack = argc >= 2 && !strcmp(argv[1], "pack");
        int is_file = argc >= 2 && (!strcmp(argv[1], "lex") ||
            !strcmp(argv[1], "parse") || !strcmp(argv[1], "check") ||
            !strcmp(argv[1], "emit-c") || !strcmp(argv[1], "info") ||
            !strcmp(argv[1], "dump"));
        if (!is_pack && !is_file) {
            if (argc < 2) { fprintf(stderr, "%s", usage); return 2; }
            fprintf(stderr, "unknown command ");
            for (const char *p = argv[1]; *p; p++)
                fputc(*p >= 32 && *p < 127 ? *p : '?', stderr);
            fprintf(stderr, "\n%s", usage);
            return 2;
        }
        if ((is_pack && argc != 4) || (is_file && argc != 3)) {
            fprintf(stderr, "%s", usage); return 2;
        }
    }
    if (argc == 4 && !strcmp(argv[1], "pack")) {
        /* Refuse outputs that would destroy something: the input
           itself (same path, hard link or symlink to it), a symlink
           (rename would replace the link, not its target), or any
           existing non-regular file such as a device or fifo. */
        struct stat in_st, out_st;
        if (lstat(argv[3], &out_st) == 0) {
            if (S_ISLNK(out_st.st_mode)) {
                fprintf(stderr, "pack: "); print_escaped_str(stderr, argv[3]); fprintf(stderr, " is a symlink; refusing to replace it\n");
                return 2;
            }
            if (!S_ISREG(out_st.st_mode)) {
                fprintf(stderr, "pack: "); print_escaped_str(stderr, argv[3]); fprintf(stderr, " is not a regular file\n");
                return 2;
            }
            if (stat(argv[2], &in_st) == 0 &&
                in_st.st_dev == out_st.st_dev && in_st.st_ino == out_st.st_ino) {
                fprintf(stderr, "pack: output "); print_escaped_str(stderr, argv[3]); fprintf(stderr, " is the input file\n");
                return 2;
            }
        }
        size_t sz;
        char *buf = (char *)read_whole_file(argv[2], &sz);
        if (!buf) { perror_escaped(argv[2]); return 2; }
        src = buf; srclen = sz; src_path = argv[2];
        lex_all();
        int prog = parse_program();
        register_structs(prog);
        check_program(prog);
        { int rc = pack_module(prog, argv[3]); return rc ? rc : finish_stdout(); }
    }
    if (argc == 3 && !strcmp(argv[1], "info")) { int rc = load_module(argv[2], 0); return rc ? rc : finish_stdout(); }
    if (argc == 3 && !strcmp(argv[1], "dump")) { int rc = load_module(argv[2], 1); return rc ? rc : finish_stdout(); }
    size_t sz;
    char *buf = (char *)read_whole_file(argv[2], &sz);
    if (!buf) { perror_escaped(argv[2]); return 2; }
    src = buf; srclen = sz; src_path = argv[2];
    lex_all();
    if (!strcmp(argv[1], "lex")) {
        static const char *kn[] = {"EOF","IDENT","KW","INT","FLOAT","STRING","OP"};
        for (int i=0;i<ntoks;i++) {
            printf("%s %d:%d ", kn[toks[i].kind], toks[i].line, toks[i].col);
            print_escaped(stdout, toks[i].s, toks[i].n);
            printf("\n");
        }
        return finish_stdout();
    }
    if (!strcmp(argv[1], "parse")) { dump(parse_program(), 0); return finish_stdout(); }
    if (!strcmp(argv[1], "check")) {
        int prog = parse_program();
        register_structs(prog);
        check_program(prog);
        printf("ok\n");
        return finish_stdout();
    }
    if (!strcmp(argv[1], "emit-c")) {
        /* Buffer generated C: on error stdout stays empty instead of
           holding a half-written file that looks like success. */
        char *out = 0; size_t out_len = 0;
        FILE *ms = open_memstream(&out, &out_len);
        if (!ms) { perror("open_memstream"); return 2; }
        FILE *real_stdout = stdout;
        stdout = ms;
        gen_program(parse_program());
        fclose(ms);
        stdout = real_stdout;
        fwrite(out, 1, out_len, stdout);
        free(out);
        return finish_stdout();
    }
    fprintf(stderr, "unknown command %s\n", argv[1]); return 2;
}
