# treesitter-lsp

A language server (`TreeSitter::LSP`) for every Tree-sitter grammar, built on the
treesitter shard (`require "treesitter"` and `treesitter/ide`). The features come
from installed queries, not language code. The feature table and editor setup are in `guides/`.

## Layout

- `src/cli.cr`: the executable (`--stdio`, `--queries DIR`, `--version`).
- `src/treesitter-lsp/server.cr`: `Server` lifecycle, capabilities and dispatch.
- `transport.cr`: framing and `ResponseError`.
- `text.cr`: `Text` and `Encoding`, LSP positions ↔ UTF-8 bytes.
- `document.cr`: open documents with incremental parsing.
- `grammar.cr`: `Grammar` (lazy queries) and `Languages`.
- `semantic_tokens.cr`: the legend and the highlight-name map.
- `features.cr`: the remaining requests.
- `workspace.cr`: the index of the open documents and the files below the workspace folders: `workspace/symbol`,
  `definition`, `references`, `hover` and the call hierarchy.
- `editors/vscode`: the VSCodium/VS Code client (plain JS, `vscode-languageclient`).
- `editors/claude-code`: the Claude Code plugin (`.claude-plugin/plugin.json`, generated `.lsp.json`,
  `generate.cr`); the repository root's `.claude-plugin/marketplace.json` lists it.
- `editors/pi`: the pi extension (TypeScript, no build: `index.ts` tools and hooks, `client.ts` the LSP client,
  `test/run.ts`); the repository root's `package.json` is its pi package manifest.

## Gotchas

- `Languages#[]?` logs a grammar that fails to load once and caches the `nil`.
- A rejected query is `nil` and is logged once.
- Highlights and renames work within one document only, and need a `locals.scm`. Definitions, references, hovers
  and the call hierarchy also match `tags.scm` names across files by text only; calls are `@reference.call`
  references (tag kind `call`). A name whose `locals.scm` definition is no tags definition stays local.
- `documentSymbol` uses `tags.scm` definitions; without a `tags.scm` it lists
  the `locals.scm` definitions (except parameters, imports and labels),
  each spanning the node holding its name. A tags definition without
  `@name` (Helix style) likewise spans the node enclosing its name.
- The workspace index walks the workspace folders (`workspaceFolders`, else `rootUri`, else `rootPath`), skipping
  symbolic links, hidden directories, `node_modules` and files over 1 MiB, and caches each file's tags by
  modification time and each open document's by parse. `workspace/symbol` matches names by case-insensitive
  subsequence and returns at most 500 symbols.
- Empty strings in `initializationOptions.queryDirectories` are ignored (an unset plugin option).
- `initializationOptions.diagnostics` sets the syntax-error severity: `error` (default), `warning`, `information`,
  `hint` or `off`; an empty string keeps the default, an unknown value is logged. An `ERROR` node with errors inside
  is reported by those, so a whole-file recovery (braces split across `#ifdef` branches) is not underlined entirely.
- A `diagnostics.scm` query adds a diagnostic per `@diagnostic.<severity>` capture (bare `@diagnostic`: warning)
  with the pattern's `(#set! message "...")`, whatever `initializationOptions.diagnostics` says; the pi extension
  reports both kinds as problems.
- The Claude Code plugin's `.lsp.json` covers the extensions `FileType` knows for the grammars of treesitter's
  `tools/grammars.yml`, installed or not. Claude Code picks a server by file extension only (a `.bashrc` has none),
  so whole filenames (`Makefile`, `.bashrc`) and shebang files are unreachable there. Regenerate it with
  `crystal run editors/claude-code/generate.cr` from the repository root; it skips the official LSP plugins'
  extensions unless `--include .EXT`.
- Semantic token types come from `SemanticTokens::MAP`. A highlight name with no entry, or one mapped to `nil` (punctuation), produces no token.
- VS Code shows the semantic tokens of the best-matching provider only, so a language extension's provider hides the client's. The client's exports have `semanticTokens(document)` (absolute `[line, column, length, typeName, modifierNames]`, or `undefined`) for such an extension to merge; see `guides/vscode.rst`.
- `run.sh` calls the Electron binary `/usr/share/codium/codium` and unsets `VSCODE_IPC_HOOK_CLI`. Otherwise the `codium` launcher can hand off to a running editor and exit 0 without running the tests.
- The pi extension sends each file's text from disk (`didOpen`, then a full-text `didChange` when it differs) before
  every request, with an empty `languageId` so the server detects the grammar from the path and first line. Positions
  are UTF-16 (JavaScript string indices), the server's default. Its settings are environment variables
  (`TREESITTER_LSP`, `TREESITTER_LSP_QUERIES`): pi settings have no extension keys.
- `editors/pi` runs under pi's jiti and under Node's type stripping (`test/run.ts`): imports keep the `.ts` extension,
  types are imported with `import type`, and TypeScript-only syntax (enums, parameter properties) is unusable.
- Specs compile treesitter's bundled json grammar (`treesitter/fixture`) and write their queries to a temporary directory.
