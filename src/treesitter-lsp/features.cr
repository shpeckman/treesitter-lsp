# src/treesitter-lsp/features.cr

module TreeSitter::LSP
  # The language features, each writing the result of one request for a document.
  module Features
    # LSP `SymbolKind` by tag kind (tags query `@definition.<kind>`).
    SYMBOL_KINDS = {
      "module" => 2, "namespace" => 3, "package" => 4, "class" => 5, "method" => 6, "property" => 7, "field" => 8,
      "constructor" => 9, "enum" => 10, "interface" => 11, "function" => 12, "variable" => 13, "constant" => 14,
      "string" => 15, "number" => 16, "boolean" => 17, "array" => 18, "object" => 19, "key" => 20, "null" => 21,
      "enum_variant" => 22, "enumerator" => 22, "struct" => 23, "event" => 24, "operator" => 25, "type" => 26,
      "type_parameter" => 26, "macro" => 12, "implementation" => 5, "call" => 12, "reference" => 13, "var" => 13,
      "associated" => 22, "section" => 15,
    }

    # Locals definition kinds (`@local.definition.<kind>`) left out of the document symbols.
    OUTLINE_SKIPPED = {"parameter", "import", "label"}

    # The most diagnostics reported for one document.
    MAX_DIAGNOSTICS = 100

    # LSP `DiagnosticSeverity` by `initializationOptions.diagnostics` value; `"off"` publishes none.
    SEVERITIES = {"error" => 1, "warning" => 2, "information" => 3, "hint" => 4, "off" => nil}

    # LSP `DiagnosticSeverity` by diagnostics query capture.
    DIAGNOSTIC_CAPTURES = {
      "diagnostic.error" => 1, "diagnostic.warning" => 2, "diagnostic.information" => 3, "diagnostic.hint" => 4,
      "diagnostic" => 2,
    }

    # Writes the diagnostics of *document*: with *severity* (`nil` for none) an error per missing node and per
    # `ERROR` node without errors inside, innermost only; then a diagnostic per node its diagnostics query captures,
    # with the capture's severity and the pattern's `message` property.
    def self.diagnostics(json : JSON::Builder, document : Document, severity : Int32?) : Nil
      json.array do
        tree = document.tree || next
        count = 0
        if severity && tree.root.has_error?
          stack = [tree.root]
          while (node = stack.pop?) && count < MAX_DIAGNOSTICS
            if node.missing?
              count += 1
              diagnostic(json, document, node.start_byte, node.end_byte, "missing #{node.type}", severity)
            elsif node.error? && !inner_error?(node)
              count += 1
              diagnostic(json, document, node.start_byte, node.end_byte, error_message(document, node), severity)
            elsif node.has_error?
              (node.child_count - 1).downto(0) { |index| node.child(index).try { |child| stack << child } }
            end
          end
        end
        query = document.grammar.try(&.diagnostics) || next
        query.each_capture(tree.root, document.text.string) do |capture|
          break if count >= MAX_DIAGNOSTICS
          level = DIAGNOSTIC_CAPTURES[capture.name]? || next
          node = capture.node
          message = query.properties(capture.pattern, capture.name)["message"]? || node.type
          count += 1
          diagnostic(json, document, node.start_byte, node.end_byte, message, level)
        end
      end
    end

    # Returns whether a child of *node* holds an error; an `ERROR` node recovered around a whole region (braces
    # split across preprocessor branches) is reported by the errors inside it instead.
    private def self.inner_error?(node : Node) : Bool
      node.child_count.times { |index| return true if node.child(index).try(&.has_error?) }
      false
    end

    private def self.error_message(document : Document, node : Node) : String
      text = document.text.string.byte_slice(node.start_byte, Math.min(node.end_byte - node.start_byte, 40))
      text = text.lines.first? || ""
      text.empty? ? "syntax error" : "syntax error: unexpected #{text.strip.inspect}"
    end

    private def self.diagnostic(json : JSON::Builder, document : Document, from : Int32, to : Int32,
                                message : String, severity : Int32) : Nil
      json.object do
        json.field("range") { document.text.write_range(json, from, to) }
        json.field "severity", severity
        json.field "source", "tree-sitter"
        json.field "message", message
      end
    end

    # Writes the folding ranges of *document* from its folds query, else from its multi-line named nodes.
    def self.folding_ranges(json : JSON::Builder, document : Document) : Nil
      json.array do
        tree = document.tree || next
        rows = if query = document.grammar.try(&.folds)
                 Folds.rows(query, tree.root, document.text.string)
               else
                 node_rows(tree.root)
               end
        rows.each do |range|
          json.object do
            json.field "startLine", range.begin
            json.field "endLine", range.end
          end
        end
      end
    end

    # Returns the rows of the named nodes below *root* spanning more than one line, as `Folds.rows` does.
    private def self.node_rows(root : Node) : Array(Range(Int32, Int32))
      rows = Set(Range(Int32, Int32)).new
      stack = [root]
      while node = stack.pop?
        node.each_named_child do |child|
          last = child.end_point.column.zero? ? child.end_point.row - 1 : child.end_point.row
          next unless last > child.start_point.row
          rows << (child.start_point.row..last)
          stack << child
        end
      end
      rows.to_a.sort_by! { |range| {range.begin, -range.end} }
    end

    # Writes the document symbols of *document*: the definitions of its tags query, or of its locals query when the
    # grammar has no tags query, nested by range. A definition that spans only its name spans the enclosing node.
    def self.document_symbols(json : JSON::Builder, document : Document) : Nil
      json.array do
        tree = document.tree || next
        definitions = document.grammar.try { |grammar| definitions(grammar, tree, document.text.string) } || next
        definitions.sort_by! { |tag| {tag.range.begin, -tag.range.end} }
        symbols(json, document, definitions, 0, definitions.size)
      end
    end

    # :nodoc:
    # Returns the definitions in *tree* of *source*: the tags query ones, else the locals query ones; `nil` when the
    # grammar has neither query.
    def self.definitions(grammar : Grammar, tree : Tree, source : String) : Array(Tag)?
      tags(grammar, tree, source).try &.select(&.definition?)
    end

    # :nodoc:
    # Returns the definitions and references in *tree* of *source*: the tags query ones, else the locals query
    # definitions; `nil` when the grammar has neither query.
    def self.tags(grammar : Grammar, tree : Tree, source : String) : Array(Tag)?
      if tags = grammar.tags
        root = tree.root
        tags.tags(tree, source).map { |tag| tag.definition? ? widen(tag, root) : tag }
      elsif query = grammar.locals
        local_definitions(Locals.new(query, tree.root, source))
      end
    end

    # Returns the definitions of *locals* as tags spanning the node that holds each name, without the kinds in
    # `OUTLINE_SKIPPED`.
    private def self.local_definitions(locals : Locals) : Array(Tag)
      locals.definitions.compact_map do |definition|
        kind = definition.kind || "var"
        next if OUTLINE_SKIPPED.includes?(kind)
        name = definition.node
        whole = enclosing(name)
        Tag.new(kind, true, definition.name, whole.range, name.range, whole.start_point, whole.end_point, nil)
      end
    end

    # Returns *tag* spanning the node enclosing its name when it spans only its name (a tags pattern without `@name`).
    private def self.widen(tag : Tag, root : Node) : Tag
      return tag unless tag.range == tag.name_range
      name = root.descendant(tag.name_range.begin, tag.name_range.end) || return tag
      whole = enclosing(name)
      tag.copy_with(range: whole.range, start_point: whole.start_point, end_point: whole.end_point)
    end

    # Returns the nearest ancestor of *node* that spans more than *node*, or *node* itself at the root.
    private def self.enclosing(node : Node) : Node
      ancestor = node
      while parent = ancestor.parent
        ancestor = parent
        return ancestor unless ancestor.range == node.range
      end
      node
    end

    # Writes the symbols of *tags* from *index* while they start before *stop*, each with its nested ones; returns
    # the index after the last written.
    private def self.symbols(json : JSON::Builder, document : Document, tags : Array(Tag), index : Int32,
                             stop : Int32, limit : Int32 = Int32::MAX) : Int32
      while index < stop && tags[index].range.begin < limit
        tag = tags[index]
        index += 1
        json.object do
          json.field "name", tag.name
          json.field "kind", SYMBOL_KINDS.fetch(tag.kind, 13)
          json.field("range") { document.text.write_range(json, tag.range.begin, tag.range.end) }
          json.field("selectionRange") { document.text.write_range(json, tag.name_range.begin, tag.name_range.end) }
          if index < stop && tags[index].range.begin < tag.range.end
            json.field("children") do
              json.array { index = symbols(json, document, tags, index, stop, tag.range.end) }
            end
          end
        end
      end
      index
    end

    # Returns the local symbol at the position of *params*, with the locals of its document.
    def self.symbol(document : Document, params : JSON::Any) : {Locals, Node}?
      locals = document.locals || return
      byte = document.text.byte(params["position"])
      node = locals.symbol(byte) || return
      {locals, node}
    end

    # Writes the document highlights of the local symbol at the position of *params*: its definition as a write,
    # the other occurrences as reads.
    def self.document_highlights(json : JSON::Builder, document : Document, params : JSON::Any) : Nil
      json.array do
        locals, node = symbol(document, params) || next
        definition = locals.definition(node).try(&.node)
        locals.references(node).each do |found|
          json.object do
            json.field("range") { document.text.write_range(json, found.start_byte, found.end_byte) }
            json.field "kind", found == definition ? 3 : 2
          end
        end
      end
    end

    # Writes the range of the local symbol at the position of *params* when it has a definition, else `null`.
    def self.prepare_rename(json : JSON::Builder, document : Document, params : JSON::Any) : Nil
      locals, node = symbol(document, params) || return json.null
      return json.null unless locals.definition(node)
      document.text.write_range(json, node.start_byte, node.end_byte)
    end

    # Writes the workspace edit renaming every occurrence of the local symbol at the position of *params*, or
    # `null` when it has no definition.
    def self.rename(json : JSON::Builder, document : Document, params : JSON::Any) : Nil
      locals, node = symbol(document, params) || return json.null
      return json.null unless locals.definition(node)
      name = params["newName"].as_s
      json.object do
        json.field("changes") do
          json.object do
            json.field(document.uri) do
              json.array do
                locals.references(node).each do |found|
                  json.object do
                    json.field("range") { document.text.write_range(json, found.start_byte, found.end_byte) }
                    json.field "newText", name
                  end
                end
              end
            end
          end
        end
      end
    end

    # Writes, for each position of *params*, the chain of node ranges around it, innermost first.
    def self.selection_ranges(json : JSON::Builder, document : Document, params : JSON::Any) : Nil
      json.array do
        params["positions"].as_a.each do |position|
          byte = document.text.byte(position)
          ranges = [] of {Int32, Int32}
          node = document.tree.try(&.root.named_descendant(byte, byte))
          while node
            range = {node.start_byte, node.end_byte}
            ranges << range unless ranges.last? == range
            node = node.parent
          end
          ranges << {byte, byte} if ranges.empty?
          selection_range(json, document, ranges, 0)
        end
      end
    end

    private def self.selection_range(json : JSON::Builder, document : Document, ranges : Array({Int32, Int32}),
                                     index : Int32) : Nil
      json.object do
        from, to = ranges[index]
        json.field("range") { document.text.write_range(json, from, to) }
        json.field("parent") { selection_range(json, document, ranges, index + 1) } if index + 1 < ranges.size
      end
    end

    # Writes the edit that sets the indentation of the line of the position of *params* (`onTypeFormatting` after
    # a newline) from the indents query, or `null` when the query keeps it.
    def self.on_type_formatting(json : JSON::Builder, document : Document, params : JSON::Any) : Nil
      indents = document.grammar.try(&.indents)
      tree = document.tree
      return json.null unless indents && tree
      query, convention = indents
      row = params.dig("position", "line").as_i
      options = params["options"]
      tab_size = options["tabSize"]?.try(&.as_i?) || 4
      spaces = options["insertSpaces"]?.try(&.as_bool?) != false
      text = document.text
      rows = Indents.window(tree.root, Math.max(row - 1, 0)..row)
      width = Indents.new(query, tree.root, text.string, convention: convention, width: tab_size, tabstop: tab_size,
        rows: rows).indent(row)
      return json.null unless width
      line = text.line(row)
      current = line.size - line.lstrip(" \t").size
      indentation = spaces ? " " * width : "\t" * (width // tab_size) + " " * (width % tab_size)
      return json.null if line[0, current] == indentation
      json.array do
        json.object do
          json.field("range") { text.write_range(json, text.line_start(row), text.line_start(row) + current) }
          json.field "newText", indentation
        end
      end
    end
  end
end
