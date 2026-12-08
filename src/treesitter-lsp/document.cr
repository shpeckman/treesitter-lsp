# src/treesitter-lsp/document.cr

module TreeSitter::LSP
  # An open document: its text, the grammar it is parsed with (`nil` when none is installed) and its syntax tree,
  # parsed again incrementally after each change.
  class Document
    getter uri : String
    getter language_id : String
    getter version : Int32
    getter text : Text
    getter grammar : Grammar?
    getter tree : Tree?

    @parser : Parser?
    @locals : Locals? | Bool = false

    def initialize(@uri : String, @language_id : String, @version : Int32, text : String, encoding : Encoding,
                   @grammar : Grammar?)
      @text = Text.new(text, encoding)
      @parser = @grammar.try { |grammar| Parser.new(grammar.language) }
      parse(nil)
    end

    # Returns the file system path of a `file:` URI, else the URI's path.
    def self.path(uri : String) : String
      parsed = URI.parse(uri)
      URI.decode(parsed.path)
    rescue URI::Error
      uri
    end

    # Applies the `contentChanges` of a `textDocument/didChange` notification: a change with a `range` replaces
    # it, one without replaces the whole text. Then parses the text again from the edited tree.
    def change(version : Int32, changes : Array(JSON::Any)) : Nil
      @version = version
      tree = @tree
      changes.each do |change|
        replacement = change["text"].as_s
        if range = change["range"]?
          from = @text.byte(range["start"])
          to = Math.max(@text.byte(range["end"]), from)
          @text, edit = @text.replace(from, to, replacement)
          tree.try &.edit(edit)
        else
          @text = Text.new(replacement, @text.encoding)
          tree = nil
        end
      end
      parse(tree)
    end

    # Returns the locals of the tree when the grammar has a locals query.
    def locals : Locals?
      cached = @locals
      return cached unless cached.is_a?(Bool)
      @locals = begin
        query = @grammar.try(&.locals)
        tree = @tree
        Locals.new(query, tree.root, @text.string) if query && tree
      end
    end

    private def parse(old : Tree?) : Nil
      @locals = false
      parser = @parser || return
      @tree = parser.parse(@text.string, old)
    end
  end
end
