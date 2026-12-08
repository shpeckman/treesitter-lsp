# src/treesitter-lsp/workspace.cr

module TreeSitter::LSP
  # :nodoc:
  # The definitions in the files below the workspace folders, read with each file's grammar (`FileType.detect` on
  # its path) and cached until the file's modification time changes. Open documents are searched with their
  # current text instead.
  class Workspace
    # Directory names never searched, besides hidden ones (starting with a dot).
    SKIPPED = {"node_modules"}

    # The largest file searched, in bytes.
    MAX_FILE_SIZE = 1_048_576

    # The most symbols one search returns.
    MAX_SYMBOLS = 500

    private record Definition, name : String, kind : Int32, from : {Int32, Int32}, to : {Int32, Int32}
    private record Entry, time : Time, definitions : Array(Definition)

    getter roots : Array(String)

    @files = {} of String => Entry
    @parsers = {} of String => Parser

    def initialize(@roots : Array(String), @languages : Languages, @encoding : Encoding)
    end

    # Writes the `SymbolInformation` of each definition whose name holds the characters of *query* in order,
    # ignoring case, at most `MAX_SYMBOLS`: those of *documents* first, then those of the other files.
    def symbols(json : JSON::Builder, query : String, documents : Enumerable(Document)) : Nil
      needle = query.downcase.chars
      open = documents.to_h { |document| {Document.path(document.uri), document} }
      count = 0
      json.array do
        open.each_value do |document|
          grammar = document.grammar || next
          tree = document.tree || next
          definitions = definitions(grammar, tree, document.text) || next
          count = write(json, document.uri, definitions, needle, count)
        end
        each_file do |path, info|
          break if count >= MAX_SYMBOLS
          next if open.has_key?(path)
          definitions = file_definitions(path, info) || next
          count = write(json, "file://#{URI.encode_path(path)}", definitions, needle, count)
        end
      end
    end

    # Yields each regular file below the roots, skipping symbolic links, hidden and `SKIPPED` directories and files
    # larger than `MAX_FILE_SIZE`.
    private def each_file(&) : Nil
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

    private def file_definitions(path : String, info : File::Info) : Array(Definition)?
      name = FileType.detect(path) || return
      grammar = @languages[name]? || return
      return unless grammar.tags || grammar.locals
      entry = @files[path]?
      return entry.definitions if entry && entry.time == info.modification_time
      source = File.read(path) rescue return
      return unless source.valid_encoding?
      parser = @parsers[name] ||= Parser.new(grammar.language)
      definitions = definitions(grammar, parser.parse(source), Text.new(source, @encoding)) || return
      @files[path] = Entry.new(info.modification_time, definitions)
      definitions
    end

    private def definitions(grammar : Grammar, tree : Tree, text : Text) : Array(Definition)?
      Features.definitions(grammar, tree, text.string).try &.map do |tag|
        Definition.new(tag.name, Features::SYMBOL_KINDS.fetch(tag.kind, 13), text.position(tag.range.begin),
          text.position(tag.range.end))
      end
    end

    private def write(json : JSON::Builder, uri : String, definitions : Array(Definition), needle : Array(Char),
                      count : Int32) : Int32
      definitions.each do |definition|
        return count if count >= MAX_SYMBOLS
        next unless matches?(definition.name, needle)
        count += 1
        json.object do
          json.field "name", definition.name
          json.field "kind", definition.kind
          json.field "location" do
            json.object do
              json.field "uri", uri
              json.field "range" do
                json.object do
                  position(json, "start", definition.from)
                  position(json, "end", definition.to)
                end
              end
            end
          end
        end
      end
      count
    end

    private def position(json : JSON::Builder, key : String, position : {Int32, Int32}) : Nil
      json.field key do
        json.object do
          json.field "line", position[0]
          json.field "character", position[1]
        end
      end
    end

    private def matches?(name : String, needle : Array(Char)) : Bool
      return true if needle.empty?
      index = 0
      name.each_char do |char|
        next unless char.downcase == needle[index]
        index += 1
        return true if index == needle.size
      end
      false
    end
  end
end
