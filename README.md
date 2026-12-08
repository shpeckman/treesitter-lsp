# treesitter-lsp

One language server for every Tree-sitter grammar. It loads grammars at run time with
[treesitter](https://github.com/shpeckman/treesitter) (`Language.load`) and reads their query files, so any language
whose grammar and queries are installed gets the features below, with no per-language code.

| LSP request / notification          | From                                                            |
|-------------------------------------|-----------------------------------------------------------------|
| `publishDiagnostics`                | `ERROR` and missing nodes of the tree (syntax errors)           |
| `semanticTokens/full`               | `highlights.scm`, with `injections.scm` and `locals.scm`        |
| `foldingRange`                      | `folds.scm`, else every multi-line named node                   |
| `documentSymbol`                    | `tags.scm` definitions, else `locals.scm` ones, nested by range |
| `definition`, `references`          | `locals.scm` (same document)                                    |
| `documentHighlight`                 | `locals.scm`: the definition as a write, uses as reads          |
| `prepareRename`, `rename`           | `locals.scm` (same document, only names with a definition)      |
| `selectionRange`                    | the syntax tree                                                 |
| `onTypeFormatting` (after newline)  | `indents.scm` (Neovim or Helix captures)                        |

Documents sync incrementally and are parsed again incrementally after each change. Positions use UTF-8 or UTF-32
when the client offers them (`general.positionEncodings`), else UTF-16.

## Install

Needs Crystal >= 1.21 and a C compiler.

```sh
shards build --release        # bin/treesitter-lsp
```

Grammars and queries are installed with treesitter's `tools/grammars.sh install [NAME...]`: grammars go to
`~/.local/lib/libtree-sitter-<name>.so`, queries to `${XDG_DATA_HOME:-~/.local/share}/tree-sitter/queries/<name>/`.

## Run

```sh
treesitter-lsp [--stdio] [--queries DIR]...
```

The server speaks LSP over standard input and output. `--queries DIR` (repeatable) is searched for query files before
the installed ones, and so is each directory in the `initialize` request's `initializationOptions.queryDirectories`.
Grammar or query failures are reported with `window/logMessage`.

The grammar of a document is the one its language id names (`TreeSitter::FileType.for_language_id`), else the one its
path or first line detects (`FileType.detect`). A document without an installed grammar gets empty results.

## VSCodium / VS Code

`editors/vscode` is a client extension that starts the server for every file:

```sh
cd editors/vscode && npm install && npx vsce package
codium --install-extension treesitter-lsp-0.1.0.vsix
```

Settings: `treesitterLsp.path` (executable, default `treesitter-lsp`), `treesitterLsp.queryDirectories`,
`treesitterLsp.languages` (language ids to handle; empty for every file). Command: *Tree-sitter LSP: Restart Server*.

`editors/vscode/test/run.sh` runs the extension's checks inside VSCodium with a throwaway profile
(`CODIUM` names the editor executable, `TSLSP_QUERIES` an extra query directory).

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
```

## License

MIT
