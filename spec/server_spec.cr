# spec/server_spec.cr

require "./spec_helper"

URI_JSON = "file:///tmp/sample.json"
TEXT     = %({\n  "a": [1, 2,\n    3],\n  "b": true\n}\n)

def initialize_message(encodings = ["utf-16"], options = NamedTuple.new)
  request("initialize", {capabilities: {general: {positionEncodings: encodings}}, initializationOptions: options})
end

def open_message(text = TEXT)
  notification("textDocument/didOpen", {textDocument: {uri: URI_JSON, languageId: "json", version: 1, text: text}})
end

def document_request(method : String, extra = NamedTuple.new)
  request(method, {textDocument: {uri: URI_JSON}}.merge(extra))
end

describe TreeSitter::LSP::Server do
  it "initializes, shuts down and exits with 0" do
    replies, status = exchange([initialize_message, notification("initialized", {} of String => String),
                                request("shutdown"), notification("exit")])
    status.should eq(0)
    capabilities = result(replies, 1)["capabilities"]
    capabilities["positionEncoding"].should eq("utf-16")
    capabilities["semanticTokensProvider"]["full"].should be_true
    result(replies, 3).raw.should be_nil
  end

  it "exits with 1 without a shutdown request" do
    _, status = exchange([initialize_message, notification("exit")])
    status.should eq(1)
  end

  it "prefers utf-8 positions when the client offers them" do
    replies, _ = exchange([initialize_message(["utf-16", "utf-8"])])
    result(replies, 1)["capabilities"]["positionEncoding"].should eq("utf-8")
  end

  it "rejects requests before initialize" do
    replies, _ = exchange([request("shutdown")])
    replies[0]["error"]["code"].should eq(-32002)
  end

  it "answers an unknown method with method not found" do
    replies, _ = exchange([initialize_message, request("workspace/unknown")])
    replies.find! { |reply| reply["id"]? == 2 }["error"]["code"].should eq(-32601)
  end

  it "publishes syntax errors and clears them after an incremental fix" do
    replies, _ = exchange([
      initialize_message, open_message(%({"a": 1 "b": 2}\n)),
      notification("textDocument/didChange", {
        textDocument:   {uri: URI_JSON, version: 2},
        contentChanges: [{range: {start: {line: 0, character: 8}, end: {line: 0, character: 8}}, text: ","}],
      }),
    ])
    published = replies.select { |reply| reply["method"]? == "textDocument/publishDiagnostics" }
    published.size.should eq(2)
    first = published[0]["params"]["diagnostics"].as_a
    first.size.should eq(1)
    first[0]["source"].should eq("tree-sitter")
    published[1]["params"]["version"].should eq(2)
    published[1]["params"]["diagnostics"].as_a.should be_empty
  end

  it "publishes syntax errors with the configured severity" do
    replies, _ = exchange([initialize_message(options: {diagnostics: "hint"}), open_message(%({"a": 1 "b": 2}\n))])
    published = replies.find! { |reply| reply["method"]? == "textDocument/publishDiagnostics" }
    published["params"]["diagnostics"][0]["severity"].should eq(4)
  end

  it "publishes no diagnostics when they are off" do
    replies, _ = exchange([initialize_message(options: {diagnostics: "off"}), open_message(%({"a": 1 "b": 2}\n))])
    replies.none? { |reply| reply["method"]? == "textDocument/publishDiagnostics" }.should be_true
  end

  it "publishes the captures of the diagnostics query" do
    replies, _ = exchange([initialize_message(options: {diagnostics: "off"}),
                           open_message(%({"a": null, "b": true, "c": false}\n))], [LINTS])
    published = replies.find! { |reply| reply["method"]? == "textDocument/publishDiagnostics" }
    diagnostics = published["params"]["diagnostics"].as_a
    diagnostics.map { |item| {item["message"].as_s, item["severity"].as_i, item.dig("range", "start", "character").as_i} }
      .should eq([{"null value", 4, 6}, {"true", 2, 17}])
  end

  it "encodes semantic tokens from the highlights query" do
    replies, _ = exchange([initialize_message, open_message, document_request("textDocument/semanticTokens/full")])
    data = result(replies, 3)["data"].as_a.map(&.as_i)
    data.size.should eq(6 * 5) # two keys, three numbers, one boolean
    legend = result(replies, 1).dig("capabilities", "semanticTokensProvider", "legend", "tokenTypes").as_a
    data[0, 5].should eq([1, 2, 3, legend.index("property").not_nil!, 0])
    data[-2].should eq(legend.index("keyword"))
    data[13].should eq(legend.index("number"))
  end

  it "folds with the folds query" do
    replies, _ = exchange([initialize_message, open_message, document_request("textDocument/foldingRange")])
    ranges = result(replies, 3).as_a.map { |range| {range["startLine"].as_i, range["endLine"].as_i} }
    ranges.should eq([{0, 4}, {1, 2}])
  end

  it "outlines locals definitions when the grammar has no tags query" do
    replies, _ = exchange([initialize_message, open_message, document_request("textDocument/documentSymbol")])
    symbols = result(replies, 3).as_a
    symbols.map { |symbol| {symbol["name"].as_s, symbol["kind"].as_i} }.should eq([{"\"a\"", 8}, {"\"b\"", 8}])
    symbols[0]["range"]["end"].should eq(JSON.parse(%({"line": 2, "character": 6})))
    symbols[0]["selectionRange"]["end"].should eq(JSON.parse(%({"line": 1, "character": 5})))
  end

  it "widens tags definitions without @name to the enclosing node" do
    replies, _ = exchange([initialize_message, open_message, document_request("textDocument/documentSymbol")],
      [TAGS, QUERIES])
    symbols = result(replies, 3).as_a
    symbols.map { |symbol| {symbol["name"].as_s, symbol["kind"].as_i} }.should eq([{"\"a\"", 20}, {"\"b\"", 20}])
    symbols[0]["range"]["end"].should eq(JSON.parse(%({"line": 2, "character": 6})))
    symbols[0]["selectionRange"]["end"].should eq(JSON.parse(%({"line": 1, "character": 5})))
  end

  it "returns nested selection ranges" do
    replies, _ = exchange([initialize_message, open_message,
                           document_request("textDocument/selectionRange", {positions: [{line: 2, character: 4}]})])
    range = result(replies, 3)[0]
    range["range"]["start"].should eq(JSON.parse(%({"line": 2, "character": 4})))
    depth = 0
    while range
      depth += 1
      range = range["parent"]?
    end
    depth.should be >= 4
  end

  it "searches the definitions of the workspace files and open documents" do
    root = File.join(Dir.tempdir, "treesitter-lsp-spec-workspace-#{Process.pid}")
    Dir.mkdir_p(File.join(root, "nested"))
    Dir.mkdir_p(File.join(root, ".hidden"))
    File.write(File.join(root, "nested", "file.json"), %({"alpha": {"beta": 1}}\n))
    File.write(File.join(root, ".hidden", "skipped.json"), %({"alphabet": 1}\n))
    File.write(File.join(root, "open.json"), %({"stale": 1}\n))
    open_uri = "file://#{root}/open.json"
    begin
      replies, _ = exchange([
        request("initialize", {capabilities: {} of String => String, rootUri: "file://#{root}"}),
        notification("textDocument/didOpen", {textDocument: {uri: open_uri, languageId: "json", version: 1,
                                                             text: %({"alpine": 1}\n)}}),
        request("workspace/symbol", {query: "ALP"}),
        request("workspace/symbol", {query: "bt"}),
      ], [TAGS, QUERIES])
      result(replies, 1)["capabilities"]["workspaceSymbolProvider"].should be_true
      symbols = result(replies, 3).as_a
      symbols.map { |symbol| {symbol["name"].as_s, symbol["location"]["uri"].as_s} }.should eq([
        {"\"alpine\"", open_uri}, {"\"alpha\"", "file://#{root}/nested/file.json"},
      ])
      symbols[1]["kind"].should eq(20)
      symbols[1]["location"]["range"].should eq(JSON.parse(
        %({"start": {"line": 0, "character": 1}, "end": {"line": 0, "character": 21}})))
      result(replies, 4).as_a.map(&.["name"].as_s).should eq(["\"beta\""])
    ensure
      FileUtils.rm_rf(root)
    end
  end

  it "resolves definitions, references, hovers and calls across files" do
    root = File.join(Dir.tempdir, "treesitter-lsp-spec-calls-#{Process.pid}-root")
    Dir.mkdir_p(root)
    File.write(File.join(root, "lib.json"), %({\n  // Adds two numbers.\n  "add": "sub",\n  "sub": 1\n}\n))
    main_uri = "file://#{root}/main.json"
    lib_uri = "file://#{root}/lib.json"
    at = {textDocument: {uri: main_uri}, position: {line: 0, character: 10}}
    begin
      replies, _ = exchange([
        request("initialize", {capabilities: {} of String => String, rootUri: "file://#{root}"}),
        notification("textDocument/didOpen", {textDocument: {uri: main_uri, languageId: "json", version: 1,
                                                             text: %({"main": "add", "go": "add"}\n)}}),
        request("textDocument/definition", at),
        request("textDocument/references", at.merge({context: {includeDeclaration: true}})),
        request("textDocument/hover", at),
        request("textDocument/prepareCallHierarchy", at),
        request("callHierarchy/incomingCalls", {item: {name: "\"add\"", kind: 12, uri: lib_uri,
                                                       range: {start: {line: 2, character: 2}, end: {line: 2, character: 14}},
                                                       selectionRange: {start: {line: 2, character: 2}, end: {line: 2, character: 7}}}}),
        request("callHierarchy/outgoingCalls", {item: {name: "\"add\"", kind: 12, uri: lib_uri,
                                                       range: {start: {line: 2, character: 2}, end: {line: 2, character: 14}},
                                                       selectionRange: {start: {line: 2, character: 2}, end: {line: 2, character: 7}}}}),
      ], [CALLS])
      capabilities = result(replies, 1)["capabilities"]
      capabilities["hoverProvider"].should be_true
      capabilities["callHierarchyProvider"].should be_true
      span = ->(location : JSON::Any) { {location["uri"].as_s, location["range"]["start"]["line"].as_i,
                                         location["range"]["start"]["character"].as_i} }
      result(replies, 3).as_a.map(&span).should eq([{lib_uri, 2, 2}])
      result(replies, 4).as_a.map(&span).should eq([{main_uri, 0, 9}, {main_uri, 0, 22}, {lib_uri, 2, 2}])
      result(replies, 5)["contents"]["value"].as_s.should eq("```json\n\"add\": \"sub\",\n```\n\nAdds two numbers.")
      items = result(replies, 6).as_a
      items.map { |item| {item["name"].as_s, item["uri"].as_s, item["kind"].as_i} }.should eq([{"\"add\"", lib_uri, 12}])
      items[0]["range"]["end"].should eq(JSON.parse(%({"line": 2, "character": 14})))
      incoming = result(replies, 7).as_a
      incoming.map { |call| {call["from"]["name"].as_s, call["fromRanges"][0]["start"]["character"].as_i} }
        .should eq([{"\"main\"", 9}, {"\"go\"", 22}])
      outgoing = result(replies, 8).as_a
      outgoing.map { |call| {call["to"]["name"].as_s, call["to"]["range"]["start"]["line"].as_i,
                             call["fromRanges"][0]["start"]["character"].as_i} }.should eq([{"\"sub\"", 3, 9}])
    ensure
      FileUtils.rm_rf(root)
    end
  end

  it "answers empty results for a document without a grammar" do
    replies, _ = exchange([
      initialize_message,
      notification("textDocument/didOpen", {textDocument: {uri: "file:///tmp/a.unknown-ext", languageId: "plaintext",
                                                           version: 1, text: "hello"}}),
      request("textDocument/foldingRange", {textDocument: {uri: "file:///tmp/a.unknown-ext"}}),
      request("textDocument/definition", {textDocument: {uri: "file:///tmp/a.unknown-ext"}, position: {line: 0, character: 0}}),
    ])
    result(replies, 3).as_a.should be_empty
    result(replies, 4).raw.should be_nil
  end
end
