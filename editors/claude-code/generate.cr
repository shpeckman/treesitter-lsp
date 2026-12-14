# editors/claude-code/generate.cr
#
# Writes the plugin's `.lsp.json`: every file extension of each grammar of treesitter's registry
# (`tools/grammars.yml`) that `FileType` knows, mapped to the grammar `FileType.detect` picks for it, except the
# extensions an official Claude Code LSP plugin serves. The result does not depend on the grammars installed here: the
# server answers files whose grammar is missing with empty results.
#
#   crystal run editors/claude-code/generate.cr -- [--output FILE] [--exclude .EXT]... [--include .EXT]...

require "json"
require "option_parser"
require "yaml"
require "treesitter"
require "treesitter/ide"

# The extensions of the official LSP plugins of the claude-plugins-official marketplace; Claude Code gives a file
# extension to one server only.
OFFICIAL = %w(.c .h .cpp .cc .cxx .hpp .hxx .C .H .cs .go .java .kt .kts .lua .php .py .pyi .rb .rake .gemspec .ru
  .erb .rs .swift .ts .tsx .js .jsx .mts .cts .mjs .cjs)

output = Path[__DIR__, ".lsp.json"].to_s
excluded = OFFICIAL.to_set
OptionParser.parse do |parser|
  parser.banner = "Usage: crystal run editors/claude-code/generate.cr -- [options]"
  parser.on("-o FILE", "--output FILE", "Write to FILE (default #{output}; - for standard output)") { |file| output = file }
  parser.on("-x EXT", "--exclude EXT", "Leave out the extension EXT, such as .md (repeatable)") do |extension|
    excluded << (extension.starts_with?('.') ? extension : ".#{extension}")
  end
  parser.on("-i EXT", "--include EXT", "Keep the extension EXT even when an official plugin serves it (repeatable)") do |extension|
    excluded.delete(extension.starts_with?('.') ? extension : ".#{extension}")
  end
  parser.on("-h", "--help", "Print this help") do
    puts parser
    exit
  end
  parser.invalid_option do |option|
    STDERR.puts "generate: unknown option #{option}"
    STDERR.puts parser
    exit 2
  end
end

registry = Path[__DIR__, "..", "..", "lib", "treesitter", "tools", "grammars.yml"].normalize.to_s
grammars = begin
  YAML.parse(File.read(registry))["grammars"].as_h.keys.compact_map(&.as_s?).to_set
rescue error : File::Error | YAML::ParseException | KeyError | TypeCastError
  abort "generate: cannot read the grammar registry #{registry} (run shards install): #{error.message}"
end

mapping = {} of String => String
grammars.to_a.sort!.each do |grammar|
  TreeSitter::FileType.extensions(grammar).each do |extension|
    key = ".#{extension}"
    next if excluded.includes?(key) || mapping.has_key?(key)
    detected = TreeSitter::FileType.detect("file#{key}")
    mapping[key] = detected if detected && grammars.includes?(detected)
  end
end

abort "generate: no registry grammar has a known file extension" if mapping.empty?

json = JSON.build(2) do |builder|
  builder.object do
    builder.field "treesitter" do
      builder.object do
        builder.field "command", "treesitter-lsp"
        builder.field "args", ["--stdio"]
        builder.field "initializationOptions", {
          queryDirectories: ["${user_config.query_directory}"],
          diagnostics:      "${user_config.diagnostics}",
        }
        builder.field "extensionToLanguage" do
          builder.object { mapping.to_a.sort!.each { |key, grammar| builder.field key, grammar } }
        end
      end
    end
  end
end

if output == "-"
  puts json
else
  File.write(output, json + "\n")
  STDERR.puts "generate: #{mapping.size} extensions of #{mapping.values.uniq.size} grammars written to #{output}"
end
