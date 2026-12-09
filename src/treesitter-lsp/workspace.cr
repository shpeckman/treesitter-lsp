# src/treesitter-lsp/workspace.cr

module TreeSitter::LSP
  # :nodoc:
  # The definitions and references of the open documents and of the files below the workspace folders, read with
  # each file's grammar (`FileType.detect` on its path). A file's are cached until its modification time changes,
  # an open document's until it is parsed again. Names are matched across files by their text only.
  class Workspace
    # Directory names never searched, besides hidden ones (starting with a dot).
    SKIPPED = {"node_modules"}

    # The largest file searched, in bytes.
    MAX_FILE_SIZE = 1_048_576

    # The most symbols one search returns.
    MAX_SYMBOLS = 500

    # The most locations, call hierarchy items or incoming calls one request returns.
    MAX_RESULTS = 500

    # The most definitions one hover shows.
    MAX_HOVER = 5

    # The most characters of a definition's first line one hover shows.
    MAX_DETAIL = 200

    # The tag kind of calls.
    CALL = "call"

    private alias Position = {Int32, Int32}
    private alias Span = {Position, Position}

    # A definition or reference: its kind, the spans of its node and of its name, and its documentation.
    private record Item, name : String, kind : String, definition : Bool, range : Span, selection : Span,
      docs : String?

    # The items of one open document or file.
    private record Entry, uri : String, language : String, items : Array(Item)

    getter roots : Array(String)

    @files = {} of String => {Time, Entry}
    @open = {} of String => {Tree, Entry}
    @parsers = {} of String => Parser

    def initialize(@roots : Array(String), @languages : Languages, @encoding : Encoding,
                   @documents : Hash(String, Document))
    end

    # Writes the `SymbolInformation` of each definition whose name holds the characters of *query* in order,
    # ignoring case, at most `MAX_SYMBOLS`: those of the open documents first, then those of the other files.
    def symbols(json : JSON::Builder, query : String) : Nil
      needle = query.downcase.chars
      count = 0
      json.array do
        each_entry do |entry|
          entry.items.each do |item|
            next unless item.definition && matches?(item.name, needle)
            json.object do
              json.field "name", item.name
              json.field "kind", kind(item)
              json.field("location") { location(json, entry.uri, item.range) }
            end
            break if (count += 1) >= MAX_SYMBOLS
          end
          break if count >= MAX_SYMBOLS
        end
      end
    end

    # Writes the location of the locals definition of the name at the position of *params*, else those of the
    # definitions with its name, the document's first; `null` when there are none.
    def definition(json : JSON::Builder, document : Document, params : JSON::Any) : Nil
      name, symbol = target(document, params) || return json.null
      if symbol && (local = symbol[0].definition(symbol[1]))
        return location(json, document.uri, span(document.text, local.node))
      end
      found = definitions(name, open_entry(document), MAX_RESULTS)
      return json.null if found.empty?
      json.array { found.each { |entry, item| location(json, entry.uri, item.selection) } }
    end

    # Writes the locations of the name at the position of *params*: its locals occurrences, and unless its locals
    # definition is not a tags definition (a local name), the references with its name; definitions only when the
    # request's context includes them.
    def references(json : JSON::Builder, document : Document, params : JSON::Any) : Nil
      locations = Set({String, Span}).new
      if target = target(document, params)
        name, symbol = target
        include_declaration = params.dig?("context", "includeDeclaration").try(&.as_bool?) != false
        local = symbol.try { |(locals, node)| locals.definition(node) }
        if symbol
          locals, node = symbol
          locals.references(node).each do |found|
            next if !include_declaration && local && found == local.node
            locations << {document.uri, span(document.text, found)}
          end
        end
        unless local && !global?(document, local.node)
          each_entry(open_entry(document)) do |entry|
            entry.items.each do |item|
              next unless item.name == name && (include_declaration || !item.definition)
              locations << {entry.uri, item.selection}
              break if locations.size >= MAX_RESULTS
            end
            break if locations.size >= MAX_RESULTS
          end
        end
      end
      json.array { locations.each { |uri, span| location(json, uri, span) } }
    end

    # Writes the hover of the name at the position of *params*: the first line of its locals definition when that
    # is a local name, else the first line and documentation of each definition with its name, at most
    # `MAX_HOVER`; `null` when there are none.
    def hover(json : JSON::Builder, document : Document, params : JSON::Any) : Nil
      name, symbol = target(document, params) || return json.null
      sections = [] of String
      if symbol && (local = symbol[0].definition(symbol[1])) && !global?(document, local.node)
        text = document.text
        language = document.grammar.try(&.name) || ""
        sections << fence(language, text.line(text.row(local.node.start_byte)))
      else
        definitions(name, open_entry(document), MAX_HOVER).each do |entry, item|
          text = source(entry) || next
          section = fence(entry.language, text.line(item.range[0][0]))
          section = "#{section}\n\n#{item.docs.try(&.strip)}" if item.docs.try(&.presence)
          sections << section
        end
      end
      return json.null if sections.empty?
      json.object do
        json.field "contents" do
          json.object do
            json.field "kind", "markdown"
            json.field "value", sections.join("\n\n---\n\n")
          end
        end
      end
    end

    # Writes the call hierarchy items of the name at the position of *params*: the definition whose name is there,
    # else the definitions with that name, the document's first; `null` when there are none.
    def prepare_call_hierarchy(json : JSON::Builder, document : Document, params : JSON::Any) : Nil
      name, _ = target(document, params) || return json.null
      at = to_position(params["position"])
      entry = open_entry(document)
      here = entry.try &.items.find do |item|
        item.definition && item.name == name && inside?({at, at}, item.selection)
      end
      found = entry && here ? [{entry, here}] : definitions(name, entry, MAX_RESULTS)
      return json.null if found.empty?
      json.array { found.each { |owner, item| write_item(json, owner, item) } }
    end

    # Writes the incoming calls of the call hierarchy item of *params*: the calls with its name, grouped by the
    # innermost definition holding them, else by their file.
    def incoming_calls(json : JSON::Builder, params : JSON::Any) : Nil
      name = params.dig("item", "name").as_s
      count = 0
      json.array do
        each_entry do |entry|
          callers = {} of Item? => Array(Span)
          entry.items.each do |item|
            next unless item.name == name && !item.definition && item.kind == CALL
            caller = entry.items.select { |other| other.definition && inside?(item.selection, other.range) }
              .max_by? { |other| other.range[0] }
            (callers[caller] ||= [] of Span) << item.selection
          end
          callers.each do |caller, spans|
            json.object do
              json.field("from") { caller ? write_item(json, entry, caller) : write_file(json, entry) }
              json.field("fromRanges") { json.array { spans.each { |span| range(json, span) } } }
            end
            break if (count += 1) >= MAX_RESULTS
          end
          break if count >= MAX_RESULTS
        end
      end
    end

    # Writes the outgoing calls of the call hierarchy item of *params*: the calls within its range, grouped by name,
    # each to the first definition with that name, those of the item's file first. Calls to names without a
    # definition are left out.
    def outgoing_calls(json : JSON::Builder, params : JSON::Any) : Nil
      item = params["item"]
      within = {to_position(item["range"]["start"]), to_position(item["range"]["end"])}
      entry = entry(item["uri"].as_s) || return json.array { }
      calls = {} of String => Array(Span)
      entry.items.each do |call|
        next unless !call.definition && call.kind == CALL && inside?(call.selection, within)
        (calls[call.name] ||= [] of Span) << call.selection
      end
      return json.array { } if calls.empty?
      targets = {} of String => {Entry, Item}
      each_entry(entry) do |owner|
        owner.items.each do |definition|
          targets[definition.name] ||= {owner, definition} if definition.definition && calls.has_key?(definition.name)
        end
        break if targets.size == calls.size
      end
      json.array do
        calls.each do |name, spans|
          owner, definition = targets[name]? || next
          json.object do
            json.field("to") { write_item(json, owner, definition) }
            json.field("fromRanges") { json.array { spans.each { |span| range(json, span) } } }
          end
        end
      end
    end

    # Returns the name at the position of *params* in *document*: the locals symbol there, with the locals and its
    # node, else the name of the tag there, else the named leaf node there.
    private def target(document : Document, params : JSON::Any) : {String, {Locals, Node}?}?
      tree = document.tree || return
      text = document.text
      byte = text.byte(params["position"])
      if (locals = document.locals) && (node = locals.symbol(byte))
        return {name(document, node), {locals, node}}
      end
      at = text.position(byte)
      if item = open_entry(document).try &.items.find { |item| inside?({at, at}, item.selection) }
        return {item.name, nil}
      end
      node = tree.root.named_descendant(byte, byte) || return
      return unless node.child_count == 0
      name = name(document, node)
      {name, nil} unless name.empty?
    end

    # Returns whether *node*, a locals definition in *document*, is also a tags definition there, which other files
    # can reference.
    private def global?(document : Document, node : Node) : Bool
      return false unless document.grammar.try(&.tags)
      entry = open_entry(document) || return false
      span = span(document.text, node)
      entry.items.any? { |item| item.definition && item.selection == span }
    end

    # Returns the definitions named *name*, those of *first* first, at most *limit*.
    private def definitions(name : String, first : Entry?, limit : Int32) : Array({Entry, Item})
      found = [] of {Entry, Item}
      each_entry(first) do |entry|
        entry.items.each do |item|
          next unless item.definition && item.name == name
          found << {entry, item}
          break if found.size >= limit
        end
        break if found.size >= limit
      end
      found
    end

    # Yields *first*, the entries of the other open documents, then those of the files below the roots that are
    # not open.
    private def each_entry(first : Entry? = nil, & : Entry ->) : Nil
      @open.select! { |uri, _| @documents.has_key?(uri) }
      paths = Set(String).new
      if first
        yield first
        paths << Document.path(first.uri)
      end
      @documents.each_value do |document|
        paths << Document.path(document.uri)
        next if first && document.uri == first.uri
        entry = open_entry(document) || next
        yield entry
      end
      each_file do |path, info|
        next if paths.includes?(path)
        entry = file_entry(path, info) || next
        yield entry
      end
    end

    # Returns the entry of the open document or the file at *uri*.
    private def entry(uri : String) : Entry?
      if document = @documents[uri]?
        open_entry(document)
      else
        path = Document.path(uri)
        info = File.info?(path) || return
        file_entry(path, info) if info.file?
      end
    end

    # Returns the entry of *document*, read again when it was parsed again.
    private def open_entry(document : Document) : Entry?
      grammar = document.grammar || return
      tree = document.tree || return
      cached = @open[document.uri]?
      return cached[1] if cached && cached[0].same?(tree)
      items = items(grammar, tree, document.text) || return
      entry = Entry.new(document.uri, grammar.name, items)
      @open[document.uri] = {tree, entry}
      entry
    end

    # Returns the entry of the file at *path*, read again when its modification time changed.
    private def file_entry(path : String, info : File::Info) : Entry?
      name = FileType.detect(path) || return
      grammar = @languages[name]? || return
      return unless grammar.tags || grammar.locals
      cached = @files[path]?
      return cached[1] if cached && cached[0] == info.modification_time
      source = File.read(path) rescue return
      return unless source.valid_encoding?
      parser = @parsers[name] ||= Parser.new(grammar.language)
      items = items(grammar, parser.parse(source), Text.new(source, @encoding)) || return
      entry = Entry.new("file://#{URI.encode_path(path)}", grammar.name, items)
      @files[path] = {info.modification_time, entry}
      entry
    end

    # Returns the definitions and references of *tree*, with positions in *text*.
    private def items(grammar : Grammar, tree : Tree, text : Text) : Array(Item)?
      tags = Features.tags(grammar, tree, text.string) || return
      tags.map do |tag|
        Item.new(tag.name, tag.kind, tag.definition?,
          {text.position(tag.range.begin), text.position(tag.range.end)},
          {text.position(tag.name_range.begin), text.position(tag.name_range.end)}, tag.docs)
      end
    end

    # Returns the current text of the open document or the file of *entry*.
    private def source(entry : Entry) : Text?
      if document = @documents[entry.uri]?
        document.text
      else
        Text.new(File.read(Document.path(entry.uri)), @encoding)
      end
    rescue IO::Error
      nil
    end

    # Yields each regular file below the roots, skipping symbolic links, hidden and `SKIPPED` directories and files
    # larger than `MAX_FILE_SIZE`.
    private def each_file(& : String, File::Info ->) : Nil
      stack = @roots.reverse
      while directory = stack.pop?
        children = Dir.children(directory).sort! rescue next
        directories = [] of String
        children.each do |name|
          path = File.join(directory, name)
          info = File.info?(path, follow_symlinks: false) || next
          if info.directory?
            directories << path unless name.starts_with?('.') || SKIPPED.includes?(name)
          elsif info.file? && info.size <= MAX_FILE_SIZE
            yield path, info
          end
        end
        directories.reverse_each { |path| stack << path }
      end
    end

    private def name(document : Document, node : Node) : String
      document.text.string.byte_slice(node.start_byte, node.end_byte - node.start_byte)
    end

    private def span(text : Text, node : Node) : Span
      {text.position(node.start_byte), text.position(node.end_byte)}
    end

    private def kind(item : Item) : Int32
      Features::SYMBOL_KINDS.fetch(item.kind, 13)
    end

    private def to_position(position : JSON::Any) : Position
      {position["line"].as_i, position["character"].as_i}
    end

    private def inside?(inner : Span, outer : Span) : Bool
      (outer[0] <=> inner[0]) <= 0 && (inner[1] <=> outer[1]) <= 0
    end

    # Returns a Markdown code block of *line* in *language*, at most `MAX_DETAIL` characters.
    private def fence(language : String, line : String) : String
      line = line.strip
      line = line[0, MAX_DETAIL] if line.size > MAX_DETAIL
      "```#{language}\n#{line}\n```"
    end

    private def write_item(json : JSON::Builder, entry : Entry, item : Item) : Nil
      json.object do
        json.field "name", item.name
        json.field "kind", kind(item)
        json.field "uri", entry.uri
        json.field("range") { range(json, item.range) }
        json.field("selectionRange") { range(json, item.selection) }
      end
    end

    # Writes a call hierarchy item for the file of *entry*, the caller of its calls outside every definition.
    private def write_file(json : JSON::Builder, entry : Entry) : Nil
      start = {0, 0}
      json.object do
        json.field "name", File.basename(Document.path(entry.uri))
        json.field "kind", 1
        json.field "uri", entry.uri
        json.field("range") { range(json, {start, start}) }
        json.field("selectionRange") { range(json, {start, start}) }
      end
    end

    private def location(json : JSON::Builder, uri : String, span : Span) : Nil
      json.object do
        json.field "uri", uri
        json.field("range") { range(json, span) }
      end
    end

    private def range(json : JSON::Builder, span : Span) : Nil
      json.object do
        position(json, "start", span[0])
        position(json, "end", span[1])
      end
    end

    private def position(json : JSON::Builder, key : String, position : Position) : Nil
      json.field key do
        json.object do
          json.field "line", position[0]
          json.field "character", position[1]
        end
      end
    end

    private def matches?(name : String, needle : Array(Char)) : Bool
      index = 0
      name.each_char do |char|
        break if index == needle.size
        index += 1 if char.downcase == needle[index]
      end
      index == needle.size
    end
  end
end
