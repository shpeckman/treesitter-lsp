# src/treesitter-lsp.cr

require "json"
require "uri"
require "treesitter"
require "treesitter/ide"
require "./treesitter-lsp/transport"
require "./treesitter-lsp/text"
require "./treesitter-lsp/grammar"
require "./treesitter-lsp/document"
require "./treesitter-lsp/semantic_tokens"
require "./treesitter-lsp/features"
require "./treesitter-lsp/workspace"
require "./treesitter-lsp/server"

module TreeSitter
  # A language server for every Tree-sitter grammar: `Server` answers the Language Server Protocol over a pair of
  # IOs with what a grammar and its installed queries give.
  module LSP
    VERSION = "0.1.0"
  end
end
