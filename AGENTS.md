# treesitter-lsp

A language server (`TreeSitter::LSP`) for every Tree-sitter grammar, built on the
treesitter shard (`require "treesitter"` and `treesitter/ide`). The features come
from installed queries, not language code. The full API and feature table are in `README.md`.

## Layout

- `src/cli.cr`: the executable (`--stdio`, `--queries DIR`, `--version`).
- `src/treesitter-lsp/server.cr`: `Server` lifecycle, capabilities and dispatch.
- `transport.cr`: framing and `ResponseError`.
- `text.cr`: `Text` and `Encoding`, LSP positions ↔ UTF-8 bytes.
- `document.cr`: open documents with incremental parsing.
- `grammar.cr`: `Grammar` (lazy queries) and `Languages`.
- `semantic_tokens.cr`: the legend and the highlight-name map.
- `features.cr`: the remaining requests.
- `editors/vscode`: the VSCodium/VS Code client (plain JS, `vscode-languageclient`).

## Gotchas

- `Languages#[]?` logs a grammar that fails to load once and caches the `nil`.
- A rejected query is `nil` and is logged once.
- Locals features work within one document only, and need a `locals.scm`.
- `documentSymbol` uses `tags.scm` definitions; without a `tags.scm` it lists
  the `locals.scm` definitions (except parameters, imports and labels),
  each spanning the node holding its name. A tags definition without
  `@name` (Helix style) likewise spans the node enclosing its name.
- Semantic token types come from `SemanticTokens::MAP`. A highlight name with no entry, or one mapped to `nil` (punctuation), produces no token.
- `run.sh` calls the Electron binary `/usr/share/codium/codium` and unsets `VSCODE_IPC_HOOK_CLI`. Otherwise the `codium` launcher can hand off to a running editor and exit 0 without running the tests.
- Specs compile treesitter's bundled json grammar (`treesitter/fixture`) and write their queries to a temporary directory.
