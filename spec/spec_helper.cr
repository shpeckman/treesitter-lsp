# spec/spec_helper.cr

require "file_utils"
require "spec"
require "treesitter/fixture"
require "../src/treesitter-lsp"

TreeSitter::Fixture.library("json")
TreeSitter::Language.directories.unshift(TreeSitter::Fixture::DIRECTORY)

QUERIES = File.join(Dir.tempdir, "treesitter-lsp-spec-#{Process.pid}")
Dir.mkdir_p(File.join(QUERIES, "json"))
File.write(File.join(QUERIES, "json", "highlights.scm"), <<-SCM)
  (pair key: (string) @property)
  (number) @number
  [(true) (false)] @boolean
  SCM
File.write(File.join(QUERIES, "json", "folds.scm"), "[(object) (array)] @fold\n")
File.write(File.join(QUERIES, "json", "locals.scm"), <<-SCM)
  (object) @local.scope
  (pair key: (string) @local.definition.field)
  SCM

Spec.after_suite do
  FileUtils.rm_rf(QUERIES)
  TreeSitter::Fixture.clean
end

# Runs a server over *messages* (requests get ids from 1) and returns every message it wrote, with its exit status.
def exchange(messages : Array(NamedTuple(method: String, params: JSON::Any?, request: Bool))) : {Array(JSON::Any), Int32}
  input = IO::Memory.new
  messages.each_with_index do |message, index|
    body = JSON.build do |json|
      json.object do
        json.field "jsonrpc", "2.0"
        json.field "id", index + 1 if message[:request]
        json.field "method", message[:method]
        json.field "params", message[:params] if message[:params]
      end
    end
    input << "Content-Length: #{body.bytesize}\r\n\r\n" << body
  end
  input.rewind
  output = IO::Memory.new
  status = TreeSitter::LSP::Server.new(input, output, [QUERIES]).run
  output.rewind
  replies = [] of JSON::Any
  while header = output.gets("\r\n\r\n")
    length = header[/Content-Length: (\d+)/, 1].to_i
    replies << JSON.parse(output.read_string(length))
  end
  {replies, status}
end

def request(method : String, params = nil)
  {method: method, params: params.try { |value| JSON.parse(value.to_json) }, request: true}
end

def notification(method : String, params = nil)
  {method: method, params: params.try { |value| JSON.parse(value.to_json) }, request: false}
end

def result(replies : Array(JSON::Any), id : Int32) : JSON::Any
  replies.find! { |reply| reply["id"]? == id }["result"]
end
