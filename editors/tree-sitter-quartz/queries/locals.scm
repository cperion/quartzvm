[
  (function_definition)
  (anonymous_function)
  (lambda)
  (block)
  (colon_block)
  (for_expression)
  (if_expression)
] @local.scope

(function_definition name: (identifier) @local.definition.function)
(parameter name: (identifier) @local.definition.parameter)
(parameter) @local.definition.parameter
(rest_parameter name: (identifier) @local.definition.parameter)
(let_declaration name: (identifier) @local.definition.var)
(let_declaration declaration: (application . (_) . (identifier) @local.definition.var))
(iterator_variable name: (identifier) @local.definition.var)
(state_variable name: (identifier) @local.definition.var)

(identifier) @local.reference
