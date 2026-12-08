# src/treesitter-lsp/transport.cr

module TreeSitter::LSP
  # A JSON-RPC error a request answers with.
  class ResponseError < Exception
    PARSE_ERROR      = -32700
    INVALID_REQUEST  = -32600
    METHOD_NOT_FOUND = -32601
    INVALID_PARAMS   = -32602
    INTERNAL_ERROR   = -32603
    NOT_INITIALIZED  = -32002
    REQUEST_FAILED   = -32803

    getter code : Int32

    def initialize(@code : Int32, message : String)
      super(message)
    end
  end

  # Reads and writes Language Server Protocol messages: JSON bodies after a `Content-Length` header.
  private class Transport
    def initialize(@input : IO, @output : IO)
    end

    # Returns the next message, or `nil` at the end of the input. Raises `ResponseError` for a body that is not
    # JSON and `IO::Error` for a missing length or a truncated body.
    def read : JSON::Any?
      length = nil
      loop do
        line = @input.gets(chomp: true) || return
        break if line.empty?
        name, _, value = line.partition(':')
        length = value.strip.to_i? if name.strip.compare("Content-Length", case_insensitive: true) == 0
      end
      size = length || raise IO::Error.new("message without Content-Length")
      body = Bytes.new(size)
      @input.read_fully(body)
      begin
        JSON.parse(String.new(body))
      rescue ex : JSON::ParseException
        raise ResponseError.new(ResponseError::PARSE_ERROR, ex.message || "invalid JSON")
      end
    end

    # Writes the JSON text *body* as one message.
    def write(body : String) : Nil
      @output << "Content-Length: " << body.bytesize << "\r\n\r\n" << body
      @output.flush
    end
  end
end
