# src/treesitter-lsp/server.cr

module TreeSitter::LSP
  # A language server answering the Language Server Protocol on *input* and *output* for every grammar
  # `Language.load` finds, with the features its installed queries give.
  #
  # ```
  # server = TreeSitter::LSP::Server.new(STDIN, STDOUT)
  # exit server.run
  # ```
  class Server
    # The server's name in `serverInfo`.
    NAME = "treesitter-lsp"

    @severity : Int32? = 1

    # Creates a server reading messages from *input* and writing them to *output*; query files are searched in
    # *query_directories* first, then in those an `initialize` request's `initializationOptions.queryDirectories`
    # lists, then in `Queries.directories`.
    def initialize(input : IO, output : IO, @query_directories : Array(String) = [] of String)
      @transport = Transport.new(input, output)
      @documents = {} of String => Document
      @encoding = Encoding::UTF16
      @initialized = false
      @shutdown = false
      @languages = Languages.new(@query_directories + Queries.directories) { |message| log(message) }
      @workspace = Workspace.new([] of String, @languages, @encoding, @documents)
    end

    # Answers messages until an `exit` notification or the end of the input; returns the exit status: 0 after a
    # `shutdown` request, else 1.
    def run : Int32
      loop do
        message = begin
          @transport.read
        rescue ex : ResponseError
          respond(nil, ex)
          next
        end
        return 1 unless message
        return @shutdown ? 0 : 1 if message["method"]?.try(&.as_s?) == "exit"
        handle(message)
      end
    end

    private def handle(message : JSON::Any) : Nil
      id = message["id"]?
      method = message["method"]?.try(&.as_s?)
      return unless method # a response to a request the server never sends
      params = message["params"]? || JSON::Any.new(nil)
      if id
        result = begin
          request(method, params)
        rescue ex : ResponseError
          return respond(id, ex)
        rescue ex
          log("#{method}: #{ex.message}")
          return respond(id, ResponseError.new(ResponseError::INTERNAL_ERROR, ex.message || ex.class.name))
        end
        @transport.write(%({"jsonrpc":"2.0","id":#{id.to_json},"result":#{result}}))
      else
        begin
          notification(method, params)
        rescue ex
          log("#{method}: #{ex.message}")
        end
      end
    end

    # Returns the JSON text of the result of request *method*.
    private def request(method : String, params : JSON::Any) : String
      if method == "initialize"
        return initialize_server(params)
      end
      raise ResponseError.new(ResponseError::NOT_INITIALIZED, "server not initialized") unless @initialized
      raise ResponseError.new(ResponseError::INVALID_REQUEST, "server shut down") if @shutdown
      JSON.build do |json|
        case method
        when "shutdown"
          @shutdown = true
          json.null
        when "textDocument/semanticTokens/full"
          json.object do
            json.field "data", document(params).try { |document| SemanticTokens.encode(document, @languages) } || [] of Int32
          end
        when "textDocument/foldingRange"
          with_document(json, params, empty: true) { |document| Features.folding_ranges(json, document) }
        when "textDocument/documentSymbol"
          with_document(json, params, empty: true) { |document| Features.document_symbols(json, document) }
        when "textDocument/definition"
          with_document(json, params) { |document| @workspace.definition(json, document, params) }
        when "textDocument/references"
          with_document(json, params, empty: true) { |document| @workspace.references(json, document, params) }
        when "textDocument/hover"
          with_document(json, params) { |document| @workspace.hover(json, document, params) }
        when "textDocument/prepareCallHierarchy"
          with_document(json, params) { |document| @workspace.prepare_call_hierarchy(json, document, params) }
        when "callHierarchy/incomingCalls"
          @workspace.incoming_calls(json, params)
        when "callHierarchy/outgoingCalls"
          @workspace.outgoing_calls(json, params)
        when "textDocument/documentHighlight"
          with_document(json, params, empty: true) { |document| Features.document_highlights(json, document, params) }
        when "textDocument/prepareRename"
          with_document(json, params) { |document| Features.prepare_rename(json, document, params) }
        when "textDocument/rename"
          with_document(json, params) { |document| Features.rename(json, document, params) }
        when "textDocument/selectionRange"
          with_document(json, params, empty: true) { |document| Features.selection_ranges(json, document, params) }
        when "textDocument/onTypeFormatting"
          with_document(json, params) { |document| Features.on_type_formatting(json, document, params) }
        when "workspace/symbol"
          @workspace.symbols(json, params["query"]?.try(&.as_s?) || "")
        else
          raise ResponseError.new(ResponseError::METHOD_NOT_FOUND, "unknown method #{method}")
        end
      end
    end

    private def notification(method : String, params : JSON::Any) : Nil
      return unless @initialized && !@shutdown
      case method
      when "textDocument/didOpen"
        item = params["textDocument"]
        uri = item["uri"].as_s
        text = item["text"].as_s
        language_id = item["languageId"].as_s
        grammar = @languages.for_document(language_id, Document.path(uri), text)
        document = Document.new(uri, language_id, item["version"].as_i, text, @encoding, grammar)
        @documents[uri] = document
        publish_diagnostics(document)
      when "textDocument/didChange"
        document = document(params) || return
        document.change(params.dig("textDocument", "version").as_i, params["contentChanges"].as_a)
        publish_diagnostics(document)
      when "textDocument/didClose"
        uri = params.dig("textDocument", "uri").as_s
        @documents.delete(uri)
        notify("textDocument/publishDiagnostics") do |json|
          json.object do
            json.field "uri", uri
            json.field("diagnostics") { json.array { } }
          end
        end
      end
    end

    # Returns the paths of the `file:` workspace folders of an initialize request, else of its root.
    private def workspace_roots(params : JSON::Any) : Array(String)
      uris = params["workspaceFolders"]?.try(&.as_a?).try &.compact_map(&.dig?("uri").try(&.as_s?))
      uris = [params["rootUri"]?.try(&.as_s?)].compact if uris.nil? || uris.empty?
      roots = uris.select(&.starts_with?("file:")).map { |uri| Document.path(uri) }
      if roots.empty? && (path = params["rootPath"]?.try(&.as_s?))
        roots << path
      end
      roots.uniq
    end

    private def initialize_server(params : JSON::Any) : String
      raise ResponseError.new(ResponseError::INVALID_REQUEST, "server already initialized") if @initialized
      @initialized = true
      encodings = params.dig?("capabilities", "general", "positionEncodings").try(&.as_a?) || [] of JSON::Any
      names = encodings.compact_map(&.as_s?)
      @encoding = {Encoding::UTF8, Encoding::UTF32}.find { |encoding| names.includes?(encoding.protocol_name) } ||
                  Encoding::UTF16
      if directories = params.dig?("initializationOptions", "queryDirectories").try(&.as_a?)
        extra = directories.compact_map(&.as_s?).reject(&.empty?).map { |directory| Path[directory].expand(home: true).to_s }
        @languages = Languages.new(@query_directories + extra + Queries.directories) { |message| log(message) }
      end
      if (name = params.dig?("initializationOptions", "diagnostics").try(&.as_s?)) && !name.empty?
        if Features::SEVERITIES.has_key?(name)
          @severity = Features::SEVERITIES[name]
        else
          log("unknown diagnostics setting #{name.inspect}; expected one of #{Features::SEVERITIES.keys.join(", ")}")
        end
      end
      @workspace = Workspace.new(workspace_roots(params), @languages, @encoding, @documents)
      JSON.build do |json|
        json.object do
          json.field("capabilities") { capabilities(json) }
          json.field("serverInfo") do
            json.object do
              json.field "name", NAME
              json.field "version", VERSION
            end
          end
        end
      end
    end

    private def capabilities(json : JSON::Builder) : Nil
      json.object do
        json.field "positionEncoding", @encoding.protocol_name
        json.field("textDocumentSync") do
          json.object do
            json.field "openClose", true
            json.field "change", 2
          end
        end
        json.field("semanticTokensProvider") do
          json.object do
            json.field("legend") do
              json.object do
                json.field "tokenTypes", SemanticTokens::TOKEN_TYPES
                json.field "tokenModifiers", SemanticTokens::TOKEN_MODIFIERS
              end
            end
            json.field "full", true
          end
        end
        json.field "foldingRangeProvider", true
        json.field "documentSymbolProvider", true
        json.field "workspaceSymbolProvider", true
        json.field "definitionProvider", true
        json.field "referencesProvider", true
        json.field "hoverProvider", true
        json.field "callHierarchyProvider", true
        json.field "documentHighlightProvider", true
        json.field("renameProvider") { json.object { json.field "prepareProvider", true } }
        json.field "selectionRangeProvider", true
        json.field("documentOnTypeFormattingProvider") do
          json.object { json.field "firstTriggerCharacter", "\n" }
        end
      end
    end

    private def document(params : JSON::Any) : Document?
      @documents[params.dig("textDocument", "uri").as_s]?
    end

    # Yields the document of *params*; writes `[]` (*empty*) or `null` when it is not open.
    private def with_document(json : JSON::Builder, params : JSON::Any, empty : Bool = false, &) : Nil
      if document = document(params)
        yield document
      elsif empty
        json.array { }
      else
        json.null
      end
    end

    private def publish_diagnostics(document : Document) : Nil
      severity = @severity
      return unless severity || document.grammar.try(&.diagnostics)
      notify("textDocument/publishDiagnostics") do |json|
        json.object do
          json.field "uri", document.uri
          json.field "version", document.version
          json.field("diagnostics") { Features.diagnostics(json, document, severity) }
        end
      end
    end

    private def log(message : String) : Nil
      notify("window/logMessage") do |json|
        json.object do
          json.field "type", 3
          json.field "message", message
        end
      end
    end

    private def notify(method : String, & : JSON::Builder ->) : Nil
      body = JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "method", method
          json.field("params") { yield json }
        end
      end
      @transport.write(body)
    end

    private def respond(id : JSON::Any?, error : ResponseError) : Nil
      body = JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "id", id
          json.field("error") do
            json.object do
              json.field "code", error.code
              json.field "message", error.message
            end
          end
        end
      end
      @transport.write(body)
    end
  end
end
