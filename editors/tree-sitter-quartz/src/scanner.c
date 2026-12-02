/* External scanner for tree-sitter-quartz.
 *
 *   NEWLINE      a run of line ends / `;` (with the blank lines between, not the next line's indentation, so a
 *                body ends before its `end`), emitted only where the grammar
 *                accepts a statement separator: after an operator or inside ( … ) and [ … ] it is not valid,
 *                and the line end is whitespace (an extra), as in the Quartz parser (skip_nl)
 *   BLOCK_COLON  `:` followed by nothing but spaces / a comment up to the line end: opens a block
 *   NEG          `-` or `~` with whitespace before and a non-space after, where an argument may start:
 *                `f -1` applies f to -1, `f - 1` subtracts (the Quartz lexer's `negatom`)
 *   ENDALL_CLOSE zero-width, before the word `endall`, wherever an `end` is valid: `endall` closes every
 *                open block, one virtual `end` at a time; then the word itself is lexed (an extra)
 *   LONG_OPEN / LONG_CONTENT / LONG_CLOSE
 *                a Lua-style long string `[[ … ]]`, `[=[ … ]=]`, …: the opener's `=` count is the scanner
 *                state, and only `]` + as many `=` + `]` closes it (`[ [` stays a nested grow literal)
 *   ERROR_SENTINEL never in the grammar: valid only during error recovery, when this scanner stays quiet
 */
#include "tree_sitter/parser.h"
#include <wctype.h>

#include <stdlib.h>

enum TokenType { NEWLINE, BLOCK_COLON, NEG, ENDALL_CLOSE, LONG_OPEN, LONG_CONTENT, LONG_CLOSE, ERROR_SENTINEL };

typedef struct { int level; } Scanner;   /* `=` count of the open long string, -1 outside one */

void *tree_sitter_quartz_external_scanner_create(void) {
  Scanner *sc = malloc(sizeof *sc);
  sc->level = -1;
  return sc;
}
void tree_sitter_quartz_external_scanner_destroy(void *p) { free(p); }
unsigned tree_sitter_quartz_external_scanner_serialize(void *p, char *b) {
  b[0] = (char)((Scanner *)p)->level;
  return 1;
}
void tree_sitter_quartz_external_scanner_deserialize(void *p, const char *b, unsigned n) {
  ((Scanner *)p)->level = n ? (signed char)b[0] : -1;
}

static void skip(TSLexer *l) { l->advance(l, true); }
static void adv(TSLexer *l) { l->advance(l, false); }

/* after a `:`: only spaces and maybe a `--` comment before the line end? (does not consume) */
static bool colon_ends_line(TSLexer *l) {
  for (;;) {
    int32_t c = l->lookahead;
    if (c == ' ' || c == '\t' || c == '\r') { adv(l); continue; }
    if (c == '\n' || c == 0 || l->eof(l)) return true;
    if (c == '-') { adv(l); return l->lookahead == '-'; }
    return false;
  }
}

/* at `]`: is it `]` + `level` `=` + `]`? (consumes what it looks at) */
static bool long_close(TSLexer *l, int level) {
  adv(l);
  for (int i = 0; i < level; i++) { if (l->lookahead != '=') return false; adv(l); }
  if (l->lookahead != ']') return false;
  adv(l);
  return true;
}

bool tree_sitter_quartz_external_scanner_scan(void *payload, TSLexer *l, const bool *valid) {
  Scanner *sc = payload;
  if (valid[ERROR_SENTINEL]) return false;

  if (sc->level >= 0 && (valid[LONG_CONTENT] || valid[LONG_CLOSE])) {   /* inside a long string */
    bool any = false;
    for (;;) {
      if (l->eof(l)) {
        if (!any) return false;
        l->mark_end(l);
        l->result_symbol = LONG_CONTENT;
        return true;
      }
      if (l->lookahead == ']') {
        l->mark_end(l);
        if (long_close(l, sc->level)) {
          if (any) { l->result_symbol = LONG_CONTENT; return true; }   /* the close is the next token */
          l->mark_end(l);
          sc->level = -1;
          l->result_symbol = LONG_CLOSE;
          return true;
        }
        any = true;
        continue;
      }
      adv(l);
      any = true;
    }
  }

  bool spaced = false;
  while (l->lookahead == ' ' || l->lookahead == '\t' || l->lookahead == '\r') { skip(l); spaced = true; }

  if (valid[LONG_OPEN] && l->lookahead == '[') {         /* `[[` / `[=[` …; `[ [` is a nested grow literal */
    adv(l);
    int level = 0;
    while (l->lookahead == '=') { adv(l); level++; }
    if (l->lookahead != '[' || level > 127) return false;
    adv(l);
    l->mark_end(l);
    sc->level = level;
    l->result_symbol = LONG_OPEN;
    return true;
  }

  if (valid[ENDALL_CLOSE] && l->lookahead == 'e') {        /* `endall` ahead: a zero-width `end` */
    l->mark_end(l);                                        /* (no other token of ours starts with `e`) */
    const char *w = "endall";
    for (int i = 0; w[i]; i++) { if (l->lookahead != w[i]) return false; adv(l); }
    if (iswalnum(l->lookahead) || l->lookahead == '_') return false;
    l->result_symbol = ENDALL_CLOSE;
    return true;
  }

  if (valid[NEWLINE] && (l->lookahead == '\n' || l->lookahead == ';')) {
    while (l->lookahead == '\n' || l->lookahead == ';' || l->lookahead == ' ' || l->lookahead == '\t' || l->lookahead == '\r') {
      bool brk = l->lookahead == '\n' || l->lookahead == ';';
      adv(l);
      if (brk) l->mark_end(l);         /* the next line's indentation is not ours: a body ends before `end` */
    }
    l->result_symbol = NEWLINE;
    return true;
  }

  if (valid[BLOCK_COLON] && l->lookahead == ':') {
    adv(l);
    l->mark_end(l);
    if (colon_ends_line(l)) { l->result_symbol = BLOCK_COLON; return true; }
    return false;
  }

  if (valid[NEG] && spaced && (l->lookahead == '-' || l->lookahead == '~')) {
    int32_t c = l->lookahead;
    adv(l);
    l->mark_end(l);
    if (c == '-' && l->lookahead == '-') return false;                    /* a comment */
    if (l->lookahead && !iswspace(l->lookahead)) { l->result_symbol = NEG; return true; }
  }
  return false;
}
