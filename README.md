# treesitter-lsp

One language server for every Tree-sitter grammar. It loads grammars at run time with
[treesitter](https://github.com/shpeckman/treesitter) (`Language.load`) and reads their query files, so any language
whose grammar and queries are installed gets diagnostics, semantic tokens, folding, document and workspace symbols,
definitions and references across files, hovers, call hierarchy, highlights and renames, selection ranges and
indentation, with no per-language code.

## Install

Needs Crystal >= 1.21 and a C compiler.

```sh
shards build --release        # bin/treesitter-lsp
```

Grammars and queries are installed with treesitter's `tools/grammars.sh install [NAME...]`.

## Run

```sh
treesitter-lsp [--stdio] [--queries DIR]...
```

The server speaks LSP over standard input and output. `--queries DIR` (repeatable) is searched for query files before
the installed ones.

## Guides

- [Features](guides/features.rst): the requests and the queries they come from, positions, grammar selection, query
  directories and workspace symbols
- [VSCodium / VS Code](guides/vscode.rst): the client extension, its settings and integration checks
- [Claude Code](guides/claude_code.rst): the plugin, its marketplace and its file extensions
- [pi](guides/pi.rst): the extension's tools, syntax errors after edits, settings and checks

## Library

```crystal
require "treesitter-lsp"

exit TreeSitter::LSP::Server.new(STDIN, STDOUT, query_directories: ["/path/to/queries"]).run
```

`Server#run` answers messages until `exit` or the end of the input and returns 0 after a `shutdown` request, else 1.

## Development

```sh
crystal spec                  # uses the json grammar bundled with treesitter
editors/vscode/test/run.sh    # VSCodium integration checks (needs bin/treesitter-lsp)
node editors/pi/test/run.ts   # pi extension checks (needs bin/treesitter-lsp and the python grammar)
```

## License

MIT
