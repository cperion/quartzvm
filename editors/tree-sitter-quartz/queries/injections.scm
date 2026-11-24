; C fragments handed to the C DSL verbatim (lib/c.qz): raw.stmt "…", raw.decl "…", raw.expr(t, "…"), lit(t, "…")

(application
  function: (field_expression
    object: (identifier) @_raw
    field: (identifier) @_k)
  argument: (string (string_content) @injection.content)
  (#eq? @_raw "raw")
  (#any-of? @_k "stmt" "decl" "type")
  (#set! injection.language "c")
  (#set! injection.combined))

(call
  function: (field_expression
    object: (identifier) @_raw
    field: (identifier) @_k)
  arguments: (arguments (string (string_content) @injection.content))
  (#eq? @_raw "raw")
  (#set! injection.language "c")
  (#set! injection.combined))

(call
  function: (identifier) @_lit
  arguments: (arguments (string (string_content) @injection.content))
  (#eq? @_lit "lit")
  (#set! injection.language "c")
  (#set! injection.combined))

; asm "…"
(application
  function: (identifier) @_asm
  argument: (string (string_content) @injection.content)
  (#eq? @_asm "asm")
  (#set! injection.language "asm")
  (#set! injection.combined))

((comment) @injection.content
  (#set! injection.language "comment"))
