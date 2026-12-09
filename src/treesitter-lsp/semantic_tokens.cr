# src/treesitter-lsp/semantic_tokens.cr

module TreeSitter::LSP
  # Semantic tokens from highlights queries: each highlight name maps to an LSP token type and modifiers.
  module SemanticTokens
    # The token types in the legend, by index.
    TOKEN_TYPES = %w(namespace type class enum interface struct typeParameter parameter variable property enumMember
      event function method macro keyword modifier comment string number regexp operator decorator label)

    # The token modifiers in the legend, by bit.
    TOKEN_MODIFIERS = %w(declaration definition readonly static deprecated abstract async modification documentation
      defaultLibrary)

    # Highlight name (nvim-treesitter capture, longest match wins) → token type and modifiers. Names without a
    # token type (punctuation) are listed so they hide the enclosing capture's type.
    MAP = {
      "attribute"               => {"decorator", [] of String},
      "attribute.builtin"       => {"decorator", ["defaultLibrary"]},
      "boolean"                 => {"keyword", [] of String},
      "character"               => {"string", [] of String},
      "character.special"       => {"string", [] of String},
      "comment"                 => {"comment", [] of String},
      "comment.documentation"   => {"comment", ["documentation"]},
      "constant"                => {"variable", ["readonly"]},
      "constant.builtin"        => {"variable", ["readonly", "defaultLibrary"]},
      "constant.macro"          => {"macro", [] of String},
      "constant.numeric"        => {"number", [] of String},
      "constructor"             => {"class", [] of String},
      "constructor.builtin"     => {"class", ["defaultLibrary"]},
      "embedded"                => {nil, [] of String},
      "enum"                    => {"enum", [] of String},
      "field"                   => {"property", [] of String},
      "function"                => {"function", [] of String},
      "function.builtin"        => {"function", ["defaultLibrary"]},
      "function.macro"          => {"macro", [] of String},
      "function.method"         => {"method", [] of String},
      "function.method.builtin" => {"method", ["defaultLibrary"]},
      "interface"               => {"interface", [] of String},
      "keyword"                 => {"keyword", [] of String},
      "keyword.directive"       => {"macro", [] of String},
      "keyword.function"        => {"keyword", [] of String},
      "keyword.modifier"        => {"modifier", [] of String},
      "keyword.operator"        => {"operator", [] of String},
      "label"                   => {"label", [] of String},
      "macro"                   => {"macro", [] of String},
      "markup.heading"          => {"keyword", [] of String},
      "markup.link.url"         => {"string", [] of String},
      "markup.raw"              => {"string", [] of String},
      "method"                  => {"method", [] of String},
      "module"                  => {"namespace", [] of String},
      "module.builtin"          => {"namespace", ["defaultLibrary"]},
      "namespace"               => {"namespace", [] of String},
      "number"                  => {"number", [] of String},
      "operator"                => {"operator", [] of String},
      "parameter"               => {"parameter", [] of String},
      "property"                => {"property", [] of String},
      "punctuation"             => {nil, [] of String},
      "string"                  => {"string", [] of String},
      "string.regexp"           => {"regexp", [] of String},
      "string.special.symbol"   => {"enumMember", [] of String},
      "structure"               => {"struct", [] of String},
      "tag"                     => {"type", [] of String},
      "tag.attribute"           => {"property", [] of String},
      "type"                    => {"type", [] of String},
      "type.builtin"            => {"type", ["defaultLibrary"]},
      "type.definition"         => {"type", ["definition"]},
      "type.parameter"          => {"typeParameter", [] of String},
      "variable"                => {"variable", [] of String},
      "variable.builtin"        => {"variable", ["defaultLibrary"]},
      "variable.member"         => {"property", [] of String},
      "variable.parameter"      => {"parameter", [] of String},
    }

    # The highlight names a `HighlightConfiguration` is configured with.
    HIGHLIGHT_NAMES = MAP.keys

    # The token type index of each highlight, or `nil` when it has no token.
    private TYPES = HIGHLIGHT_NAMES.map { |name| MAP[name][0].try { |type| TOKEN_TYPES.index!(type) } }

    # The modifier bits of each highlight.
    private MODIFIERS = HIGHLIGHT_NAMES.map do |name|
      MAP[name][1].sum { |modifier| 1 << TOKEN_MODIFIERS.index!(modifier) }
    end

    # Returns the semantic tokens of *document*, relative-encoded as the protocol's `data` array, using
    # *languages* for injected languages; empty when its grammar has no highlights query.
    def self.encode(document : Document, languages : Languages) : Array(Int32)
      config = document.grammar.try(&.highlights) || return [] of Int32
      text = document.text
      events = Highlighter.new.highlight(config, text.string) { |name| languages.injected(name).try(&.highlights) }
      data = [] of Int32
      stack = [] of Int32
      previous_line = 0
      previous_character = 0
      events.each do |event|
        case event
        in Highlighter::Start
          stack << event.highlight
        in Highlighter::End
          stack.pop?
        in Highlighter::Text
          highlight = stack.last? || next
          type = TYPES[highlight]? || next
          modifiers = MODIFIERS[highlight]
          each_line(text, event.start_byte, event.end_byte) do |from, to|
            line, character = text.position(from)
            _, end_character = text.position(to)
            next if end_character <= character
            data << line - previous_line
            data << (line == previous_line ? character - previous_character : character)
            data << end_character - character << type << modifiers
            previous_line = line
            previous_character = character
          end
        end
      end
      data
    end

    # Yields the part of bytes *from* to *to* on each line they span, without the line ends.
    private def self.each_line(text : Text, from : Int32, to : Int32, &) : Nil
      row = text.row(from)
      while from < to
        stop = Math.min(text.line_end(row), to)
        yield from, stop if stop > from
        row += 1
        from = text.line_start(row)
      end
    end
  end
end
