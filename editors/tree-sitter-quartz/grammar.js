/**
 * Tree-sitter grammar for Quartz (.qz) — see SYNTAX.md and SPEC §17.
 *
 * Whitespace matters in Quartz, and some tokens come from the external scanner (src/scanner.c):
 *   _newline       a line end (or `;`) is a statement separator only where the grammar accepts one:
 *                  after an operator, inside ( … ) and [ … ] it is whitespace
 *   _block_colon   a `:` that ends its line opens a block (`f x:` … `end`)
 *   _neg           `f -1` / `f ~x`: a `-` or `~` with a space before and none after is an argument
 *   _endall_close  before the word `endall`: a zero-width `end` for every block it closes
 * Touching forms use token.immediate: `f(a, b)` call, `t[i]` index, `M@str`, `o:m` method, `do(x) e`.
 *
 * The tree follows Quartz's own reading, which keeps the grammar nearly unambiguous:
 *   - a statement with `=` is an assignment whose left side parses as an expression: `x = e`, `t.f = e`,
 *     and a word declaration `struct Block = [ … ]`, whose left side is the application `struct Block`
 *     (it means `let Block = struct (…)`); the highlight queries pick the name out of the application;
 *   - decorators are applications too: `export fun f(…) = …` applies `export` to the definition.
 */

const PREC = {
  or: 1, and: 2, not: 3, compare: 4, concat: 5, bitor: 6, bitxor: 7, bitand: 8, shift: 9,
  add: 10, mul: 11, unary: 12, app: 13, postfix: 14,
};

const commaSep1 = (rule) => seq(rule, repeat(seq(',', rule)));
const commaSep = (rule) => optional(commaSep1(rule));

// binary operators over an operand rule: expressions, and loop headers (whose applications take no blocks)
const binaries = (e) => {
  const table = [
    [PREC.or, 'or'], [PREC.and, 'and'],
    [PREC.compare, choice('<', '<=', '>', '>=', '==', '!=')],
    [PREC.bitor, '|'], [PREC.bitxor, '^'], [PREC.bitand, '&'], [PREC.shift, choice('<<', '>>')],
    [PREC.add, choice('+', '-')], [PREC.mul, choice('*', '/', '%')],
  ];
  return choice(
    ...table.map(([p, op]) => prec.left(p, seq(field('left', e), field('operator', op), field('right', e)))),
    prec.right(PREC.concat, seq(field('left', e), field('operator', '..'), field('right', e))),
  );
};

module.exports = grammar({
  name: 'quartz',

  externals: $ => [$._newline, $._block_colon, $._neg, $._endall_close,
    $._long_open, $._long_content, $._long_close, $._error_sentinel],

  // `endall`: the scanner closes the open blocks with zero-width ends, and the word itself is left over
  extras: $ => [/[ \t\r\n]/, $.comment, $.endall],

  word: $ => $.identifier,

  // Quartz's keywords are never names (a field may still be one: t.end, see _field_name)
  reserved: {
    global: $ => ['let', 'var', 'in', 'do', 'end', 'endall', 'def', 'fun', 'if', 'then', 'else', 'for', 'is',
      'and', 'or', 'not', 'nil', 'true', 'false', 'print', 'return', 'defer'],
  },

  conflicts: $ => [
    [$.parameters, $.signature],
    [$._type_atom, $._postfix],
    [$._type_atom, $._primary],
    [$._type, $.type_application],
    [$.parameters],
    [$.table_definition, $._primary],
    [$.function_definition, $.anonymous_function],
  ],

  rules: {
    source_file: $ => optional($._lines),

    // ---- lines: statements separated by line ends (never empty: a body is optional where used) ------
    _lines: $ => choice(
      seq(repeat($._newline), $._statement, repeat(seq(repeat1($._newline), $._statement)), repeat($._newline)),
      repeat1($._newline),
    ),
    // a body opens on its own line (`then ⏎`, `do ⏎`, `: ⏎`, `= ⏎`) and is indented; an inline body continues its
    // opener's line (`then x`, `else if …`): indents.scm indents only the first, so `else if` chains stay flat
    body: $ => choice(seq(repeat1($._newline), $._statement, repeat(seq(repeat1($._newline), $._statement)), repeat($._newline)), repeat1($._newline)),
    inline_body: $ => seq($._statement, repeat(seq(repeat1($._newline), $._statement)), repeat($._newline)),
    _body: $ => choice($.body, $.inline_body),

    _statement: $ => choice(
      $.import_statement,
      $.table_definition,
      $.assignment,
      $.return_statement,
      $.defer_statement,
      $._expression_list,
    ),

    import_statement: $ => seq('import', field('module', $.module_path)),
    module_path: $ => seq($.identifier, repeat(seq(token.immediate('.'), alias(token.immediate(/[A-Za-z_][A-Za-z0-9_]*/), $.identifier)))),
    endall: $ => 'endall',
    return_statement: $ => prec.right(seq('return', optional($._expression_list))),
    defer_statement: $ => seq('defer', choice($.colon_block, $._statement)),   // defer do … end is a block statement

    _expression_list: $ => prec.right(commaSep1($._expression)),

    // x = e  |  a, b = e  |  t.f = e  |  word name args = e  (a word declaration: the left side is an application)
    assignment: $ => prec.right(seq(
      field('left', commaSep1($._expression)),
      optional(seq(':', field('type', $._type))),
      '=',
      optional($._newline),
      field('right', choice($._expression_list, $.colon_block)),
      optional(seq('in', optional($._body), $._end)),
    )),

    // ---- definitions -------------------------------------------------------------------------
    // fun name stages [: R] = expr   |   … =  ⏎ lines end      (also an expression: … in … end)
    function_definition: $ => prec.right(seq(
      'fun',
      field('name', choice($.identifier, $.meta_name)),
      field('parameters', repeat1(choice($.parameters, alias($.identifier, $.parameter)))),
      optional(seq(':', field('return_type', $._type))),
      '=',
      field('body', choice(seq($.body, $._end), $._expression)),     // a body opens with its line end
      optional(seq('in', optional($._body), $._end)),
    )),

    // let / var name [: T] = e  |  let a, b = e  |  let u32 n = 0 (a word declaration)  [in … end]
    let_declaration: $ => prec.right(seq(
      choice('let', 'var'),
      commaSep1(choice(
        seq(field('name', $.identifier), optional(seq(':', field('type', $._type)))),
        field('declaration', $.application),
        $.discard,
      )),
      '=',
      optional($._newline),
      field('value', choice($._expression_list, $.colon_block)),
      optional(seq('in', optional($._body), $._end)),
    )),
    discard: $ => '_',

    table_definition: $ => seq('def', field('name', $.identifier), '=', optional($._table_entries), $._end),

    // ---- parameters and types ----------------------------------------------------------------
    parameters: $ => seq('(', commaSep(choice($.parameter, $.rest_parameter)), ')', optional(seq(':', field('return_type', $._type)))),
    parameter: $ => seq(field('name', $.identifier), optional(seq(':', field('type', $._type)))),
    rest_parameter: $ => seq(field('name', $.identifier), '...'),
    _signature_type: $ => alias($.type_application, $.type),           // fun (ptr T, int): R

    _type: $ => choice($._postfix, $.type_application),
    type_application: $ => prec.left(seq($._postfix, repeat1($._type_atom))),
    _type_atom: $ => choice($.identifier, $.field_expression, $.parenthesized_expression, $.number, $.string, $.call),

    // ---- expressions -------------------------------------------------------------------------
    _expression: $ => choice(
      $.binary_expression, $.not_expression, $.is_expression, $.unary_expression, $.print_expression,
      $.application, $._postfix,
    ),
    binary_expression: $ => binaries($._expression),
    not_expression: $ => prec(PREC.not, seq('not', $._expression)),
    is_expression: $ => prec.left(PREC.compare, seq($._expression, 'is', $._expression)),
    unary_expression: $ => prec(PREC.unary, seq(field('operator', choice('-', '~')), $._expression)),
    print_expression: $ => prec.right(seq('print', $._expression)),

    // f x y: juxtaposition applies one argument at a time
    application: $ => prec.left(PREC.app, seq(field('function', $._postfix), repeat1(field('argument', $._argument)))),
    _argument: $ => choice($._postfix, $.negative_argument, $.colon_block),
    negative_argument: $ => seq(alias($._neg, '-'), $._postfix),

    _postfix: $ => choice($.call, $.index_expression, $.field_expression, $.meta_expression, $.method_reference, $._primary),
    call: $ => prec(PREC.postfix, seq(field('function', $._postfix), field('arguments', $.arguments))),
    arguments: $ => seq(token.immediate('('), commaSep(choice($._expression, $.spread)), ')'),
    spread: $ => seq($._expression, '...'),
    index_expression: $ => prec(PREC.postfix, seq(field('object', $._postfix), token.immediate('['), field('index', $._expression), ']')),
    field_expression: $ => prec(PREC.postfix, seq(field('object', $._postfix), '.', field('field', $._field_name))),
    _field_name: $ => choice($.identifier, $.meta_name, ...['in', 'end', 'do', 'fun', 'def', 'for', 'if', 'then', 'else', 'let', 'var', 'return', 'defer', 'print', 'is', 'and', 'or', 'not'].map(k => alias(k, $.identifier))),   // t.end, x.in
    meta_expression: $ => prec(PREC.postfix, seq(field('object', $._postfix), field('meta', alias(token.immediate(/@[A-Za-z_][A-Za-z0-9_]*/), $.meta_name)))),
    // `o:m` — one token, so `x: T` (a space after the colon) is never a method
    method_reference: $ => prec(PREC.postfix, seq(field('object', $._postfix), field('method', alias(token.immediate(/:[A-Za-z_][A-Za-z0-9_]*/), $.method)))),

    _primary: $ => choice(
      $.identifier, $.number, $.string, $.nil, $.true, $.false, $.meta_name, $.meta_root,
      $.unit, $.parenthesized_expression, $.table, $.def_table,
      $.anonymous_function, $.signature, $.lambda, $.block,
      $.if_expression, $.for_expression, $.let_declaration, $.function_definition,
    ),
    parenthesized_expression: $ => seq('(', $._expression, ')'),
    unit: $ => seq('(', ')'),

    // [k = v, …] or [a, b, …]; newlines inside are whitespace
    table: $ => seq('[', commaSep(choice($.entry, $._expression)), optional(','), ']'),
    entry: $ => seq(field('key', choice($.identifier, $.meta_name)), '=', field('value', $._expression)),
    // def … end: entries `k = v`, `word name = v`, `fun k … = …`, `def k = … end`
    def_table: $ => seq('def', optional($._table_entries), $._end),
    _table_entries: $ => choice(
      seq(repeat(choice($._newline, ',')), $._table_entry, repeat(seq(repeat1(choice($._newline, ',')), $._table_entry)), repeat(choice($._newline, ','))),
      repeat1(choice($._newline, ',')),
    ),
    def_entry: $ => prec.right(seq(field('key', $._expression), optional(seq(':', field('type', $._type))), '=', optional($._newline), field('value', choice($._expression, $.colon_block)))),
    _table_entry: $ => choice(alias($.def_entry, $.entry), $.function_definition, $.table_definition),

    // `fun` makes functions (local return), `do` makes blocks (transparent return)
    // fun x do … end  |  fun (a, b): R do … end
    anonymous_function: $ => seq(
      'fun',
      field('parameters', repeat1(choice($.parameters, alias($.identifier, $.parameter), 'fun'))),
      $._block_open, field('body', optional($._body)), $._end,
    ),
    // fun (ptr T, int): R — a function type
    signature: $ => seq('fun', '(', commaSep(choice($.parameter, $._signature_type)), ')', ':', field('return_type', $._type)),
    lambda: $ => prec.right(seq(
      'do', alias(token.immediate('('), '('), commaSep(choice($.parameter, $.rest_parameter)), ')',
      repeat(seq(alias(token.immediate('('), '('), commaSep(choice($.parameter, $.rest_parameter)), ')')),
      field('body', $._expression),
    )),
    block: $ => seq('do', optional($._body), $._end),
    colon_block: $ => seq($._block_colon, optional($._body), $._end),
    _block_open: $ => choice('do', $._block_colon),

    if_expression: $ => seq(
      'if', field('condition', $._expression), 'then',
      field('consequence', optional($._body)),
      optional(seq('else', field('alternative', optional($._body)))),
      $._end,
    ),

    // for c do … end  |  for x, y in e do … end  |  for i = 0, j = 1: … end (state loops)
    for_expression: $ => seq(
      'for',
      choice(
        field('condition', $._condition),
        seq(commaSep1($.state_variable), optional(seq(',', commaSep1($.iterator_variable), 'in', field('iterable', commaSep1($._condition))))),
        seq(commaSep1($.iterator_variable), 'in', field('iterable', commaSep1($._condition))),
      ),
      $._block_open,
      field('body', optional($._body)),
      $._end,
    ),
    state_variable: $ => seq(field('name', $.identifier), optional(seq(':', field('type', $._type))), '=', field('value', $._condition)),
    iterator_variable: $ => seq(field('name', choice($.identifier, $.discard)), optional(seq(':', field('type', $._type)))),

    // a loop header's expressions: their applications take no block arguments (the block is the loop's)
    _condition: $ => choice(
      alias($.condition_binary, $.binary_expression),
      alias($.condition_not, $.not_expression),
      alias($.condition_is, $.is_expression),
      alias($.condition_unary, $.unary_expression),
      alias($.condition_application, $.application),
      $._condition_atom,
    ),
    condition_binary: $ => binaries($._condition),
    condition_not: $ => prec(PREC.not, seq('not', $._condition)),
    condition_is: $ => prec.left(PREC.compare, seq($._condition, 'is', $._condition)),
    condition_unary: $ => prec(PREC.unary, seq(field('operator', choice('-', '~')), $._condition)),
    condition_application: $ => prec.left(PREC.app, seq(field('function', $._condition_atom), repeat1(field('argument', choice($._condition_atom, $.negative_argument))))),
    _condition_atom: $ => choice(
      alias($.condition_call, $.call), alias($.condition_index, $.index_expression),
      alias($.condition_field, $.field_expression), alias($.condition_meta, $.meta_expression),
      alias($.condition_method, $.method_reference),
      $.identifier, $.number, $.string, $.nil, $.true, $.false, $.meta_name, $.meta_root,
      $.unit, $.parenthesized_expression, $.table, $.if_expression,
    ),
    condition_call: $ => prec(PREC.postfix, seq(field('function', $._condition_atom), field('arguments', $.arguments))),
    condition_index: $ => prec(PREC.postfix, seq(field('object', $._condition_atom), token.immediate('['), field('index', $._expression), ']')),
    condition_field: $ => prec(PREC.postfix, seq(field('object', $._condition_atom), '.', field('field', $._field_name))),
    condition_meta: $ => prec(PREC.postfix, seq(field('object', $._condition_atom), field('meta', alias(token.immediate(/@[A-Za-z_][A-Za-z0-9_]*/), $.meta_name)))),
    condition_method: $ => prec(PREC.postfix, seq(field('object', $._condition_atom), field('method', alias(token.immediate(/:[A-Za-z_][A-Za-z0-9_]*/), $.method)))),

    _end: $ => choice('end', $._endall_close),     // `endall` closes every open block

    // ---- tokens ------------------------------------------------------------------------------
    identifier: $ => /[A-Za-z_][A-Za-z0-9_]*/,
    meta_name: $ => /@[A-Za-z_][A-Za-z0-9_]*/,
    meta_root: $ => '@',
    number: $ => token(choice(/\d+\.\d+([eE][+-]?\d+)?/, /\d+[eE][+-]?\d+/, /\d+/)),
    string: $ => choice(
      seq('"', repeat(choice($.string_content, $.escape_sequence)), token.immediate('"')),
      // Lua-style long string `[[ … ]]` / `[=[ … ]=]`: raw, multi-line (src/scanner.c matches the level)
      seq($._long_open, optional(alias($._long_content, $.string_content)), $._long_close)),
    string_content: $ => token.immediate(prec(1, /[^"\\\n]+/)),
    escape_sequence: $ => token.immediate(/\\[ntr0\\"]/),
    nil: $ => 'nil',
    true: $ => 'true',
    false: $ => 'false',
    comment: $ => token(seq('--', /.*/)),
  },
});
