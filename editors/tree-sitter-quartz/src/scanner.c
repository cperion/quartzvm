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
 *   ERROR_SENTINEL never in the grammar: valid only during error recovery, when this scanner stays quiet
 */
#include "tree_sitter/parser.h"
#include <wctype.h>

enum TokenType { NEWLINE, BLOCK_COLON, NEG, ENDALL_CLOSE, ERROR_SENTINEL };

void *tree_sitter_quartz_external_scanner_create(void) { return NULL; }
void tree_sitter_quartz_external_scanner_destroy(void *p) { (void)p; }
unsigned tree_sitter_quartz_external_scanner_serialize(void *p, char *b) { (void)p; (void)b; return 0; }
void tree_sitter_quartz_external_scanner_deserialize(void *p, const char *b, unsigned n) { (void)p; (void)b; (void)n; }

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

bool tree_sitter_quartz_external_scanner_scan(void *payload, TSLexer *l, const bool *valid) {
  (void)payload;
  if (valid[ERROR_SENTINEL]) return false;

  bool spaced = false;
  while (l->lookahead == ' ' || l->lookahead == '\t' || l->lookahead == '\r') { skip(l); spaced = true; }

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
