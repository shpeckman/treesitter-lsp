# src/cli.cr

require "option_parser"
require "./treesitter-lsp"

directories = [] of String
OptionParser.parse do |parser|
  parser.banner = "Usage: treesitter-lsp [--stdio] [--queries DIR]..."
  parser.on("--stdio", "Use standard input and output (the default)") { }
  parser.on("-q DIR", "--queries DIR", "Search DIR for query files first (repeatable)") do |directory|
    directories << Path[directory].expand(home: true).to_s
  end
  parser.on("-v", "--version", "Print the version") do
    puts TreeSitter::LSP::VERSION
    exit
  end
  parser.on("-h", "--help", "Print this help") do
    puts parser
    exit
  end
  parser.invalid_option do |option|
    STDERR.puts "treesitter-lsp: unknown option #{option}"
    STDERR.puts parser
    exit 2
  end
end

STDOUT.sync = false
exit TreeSitter::LSP::Server.new(STDIN, STDOUT, directories).run
