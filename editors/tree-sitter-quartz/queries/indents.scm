; A body starts at the line end after `then` / `else` / `do` / `:` / `=`, so it indents the lines after
; its opener; `else if c then` opens two bodies on one row and indents once: the chain stays flat.
[
  (body)
  (table)
  (arguments)
  (parameters)
  (def_table)
  (table_definition)
] @indent.begin

[
  "]"
  ")"
] @indent.branch

(def_table "end" @indent.branch)
(table_definition "end" @indent.branch)

(comment) @indent.auto

; f(a, fun x do ⏎ … ⏎ end): the `end` closes the row that opened both
(arguments (_ "end" @indent.branch))
