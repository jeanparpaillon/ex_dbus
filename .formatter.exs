# The declarations of a contract (`DBus.Interface`), here and in a project that
# has `import_deps: [:ex_dbus]`.
locals_without_parens = [method: 1, method: 2, arg: 3]

# Used by "mix format"
[
  inputs: ["{mix,.formatter}.exs", "{config,examples,lib,test}/**/*.{ex,exs}"],
  line_length: 98,
  locals_without_parens: locals_without_parens,
  export: [locals_without_parens: locals_without_parens]
]
