; Quartz highlights — later patterns win, so the general ones come first.
;
; What the colours say, following the language's own sugars:
;   a name being bound          fun f … =   let x =   struct Block =   [k = v]   (a, b) params
;   the word that binds it      `struct` in `struct Block = …` (a word declaration), `u32` in `let u32 n`
;   decorators                  the words before `fun` / `let` / `var`: export static inline …
;   meta slots                  @get @str @if …  and the meta root @ / @.io
;   types                       after `:`, in a let word position, Capitalized names, and the C DSL's types

; ---- general --------------------------------------------------------------------------------

(identifier) @variable

((identifier) @type
  (#lua-match? @type "^[A-Z]"))

((identifier) @constant
  (#lua-match? @constant "^[A-Z][A-Z0-9_]+$"))

; ---- literals -------------------------------------------------------------------------------

(number) @number
((number) @number.float
  (#lua-match? @number.float "[.eE]"))
(string) @string
(escape_sequence) @string.escape
(nil) @constant.builtin
[(true) (false)] @boolean
(comment) @comment @spell
(discard) @variable.builtin

; ---- keywords -------------------------------------------------------------------------------

["let" "var" "def" "do" "in" "end" (endall)] @keyword
"fun" @keyword.function
["if" "then" "else"] @keyword.conditional
"for" @keyword.repeat
["return" "defer"] @keyword.return
"import" @keyword.import
["and" "or" "not" "is"] @keyword.operator

(print_expression "print" @function.builtin)

; ---- operators and punctuation -------------------------------------------------------------

["+" "-" "*" "/" "%" "~" "<" "<=" ">" ">=" "==" "!=" "|" "^" "&" "<<" ">>" ".." "="] @operator
["(" ")" "[" "]"] @punctuation.bracket
["," "." ":"] @punctuation.delimiter
["..."] @punctuation.special

; ---- builtins -------------------------------------------------------------------------------

; Quartz builtins
((identifier) @function.builtin
  (#any-of? @function.builtin
    "grow" "str" "dbl" "int" "bool" "table" "val" "void" "cptr" "actor" "string" "meta" "union" "extern" "len" "entries" "keys"))

; the meta root and its modules: @  @.io  @.fields
(meta_root) @module.builtin
(field_expression
  object: (meta_root)
  field: (identifier) @function.builtin)

; ---- members, calls, methods ----------------------------------------------------------------

(field_expression
  field: (identifier) @variable.member)

(call
  function: (identifier) @function.call)
(call
  function: (field_expression
    field: (identifier) @function.method.call))

(application
  function: (identifier) @function.call)
(application
  function: (field_expression
    field: (identifier) @function.method.call))

(method) @function.method.call

; ---- definitions ----------------------------------------------------------------------------

(function_definition
  name: (identifier) @function)
(function_definition
  name: (meta_name) @function)

(parameter) @variable.parameter                        ; a bare stage: fun f x y = …
(parameter
  name: (identifier) @variable.parameter)
(rest_parameter
  name: (identifier) @variable.parameter)
(state_variable
  name: (identifier) @variable)
(iterator_variable
  name: (identifier) @variable)

(let_declaration
  name: (identifier) @variable)

; table keys
(entry
  key: (identifier) @property)
(table_definition
  name: (identifier) @variable)

; ---- types ----------------------------------------------------------------------------------

(parameter type: (identifier) @type)
(parameters return_type: (identifier) @type)
(function_definition return_type: (identifier) @type)
(signature return_type: (identifier) @type)
(let_declaration type: (identifier) @type)
(state_variable type: (identifier) @type)
(iterator_variable type: (identifier) @type)
(assignment type: (identifier) @type)
(type_application (identifier) @type)
(type (identifier) @type)
(type_application
  (field_expression field: (identifier) @type))

; ---- word declarations: <word> <name> <args…> = <expr> --------------------------------------
; The left side of `=` is an application: its function is the word, its first argument the name.

(assignment
  left: (application
    function: (identifier) @function.macro
    .
    argument: (identifier) @variable))
(assignment
  left: (application
    function: (field_expression field: (identifier) @function.macro)       ; c.unit cvm = do … end
    .
    argument: (identifier) @variable))
(assignment
  left: (application
    function: (call function: (identifier) @function.macro)
    .
    argument: (identifier) @variable))

; the word's name is a function when the value is one: `helper add = fun (a, b) …`
(assignment
  left: (application
    .
    (_)
    .
    argument: (identifier) @function)
  right: [(anonymous_function) (lambda)])

; struct / union / enum / type name the type they declare
(assignment
  left: (application
    function: (identifier) @keyword.type
    .
    argument: (identifier) @type.definition)
  (#any-of? @keyword.type "struct" "union" "enum" "type"))
(assignment
  left: (application
    function: (identifier) @keyword.directive
    .
    argument: (identifier) @constant)
  (#eq? @keyword.directive "define"))
(assignment
  left: (application
    function: (identifier) @keyword.directive
    .
    argument: (identifier) @label)
  (#eq? @keyword.directive "label"))

; inside def … end
(entry
  key: (application
    function: (identifier) @function.macro
    .
    argument: (identifier) @property))

; let u32 n = 0   var VM vm = zero   let (arr cstr 3) names = …   — the word builds the value: a type
(let_declaration
  declaration: (application
    function: (identifier) @type
    .
    argument: (identifier) @variable))
(let_declaration
  declaration: (application
    function: (_)
    .
    argument: (identifier) @variable))

; the C DSL's types (lib/c.qz)
((identifier) @type.builtin
  (#any-of? @type.builtin
    "void" "bool" "char" "schar" "uchar" "short" "ushort" "int" "uint" "long" "ulong" "llong" "ullong"
    "i8" "u8" "i16" "u16" "i32" "u32" "i64" "u64" "f32" "f64" "usize" "isize" "uintptr" "intptr" "cstr"
    "ptr" "const" "volatile" "restrict" "arr" "flex" "variadic"))

; ---- decorators: <words…> fun|let|var … -----------------------------------------------------

(application
  function: (identifier) @attribute
  argument: [(function_definition) (let_declaration)])
(application
  function: (call function: (identifier) @attribute)
  argument: [(function_definition) (let_declaration)])
(application
  argument: (identifier) @attribute
  .
  argument: [(function_definition) (let_declaration)])
(application
  argument: (identifier) @attribute
  argument: [(function_definition) (let_declaration)])
(application
  argument: (call function: (identifier) @attribute)
  argument: [(function_definition) (let_declaration)])

; ---- modules, meta --------------------------------------------------------------------------

(module_path (identifier) @module)

(meta_name) @attribute.builtin
(function_definition name: (meta_name) @function)

; in a function type an untyped entry is a type: fun (T, T): T   (fun (fmt: cstr): int names its parameter)
(signature
  (parameter
    !type
    name: (identifier) @type))
