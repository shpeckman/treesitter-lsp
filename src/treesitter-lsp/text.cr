# src/treesitter-lsp/text.cr

module TreeSitter::LSP
  # The unit of the `character` of an LSP position: UTF-8 bytes, UTF-16 code units (the protocol's default) or
  # code points.
  enum Encoding
    UTF8
    UTF16
    UTF32

    # Returns the encoding the protocol names *name* (`"utf-8"`, `"utf-16"`, `"utf-32"`), or `nil`.
    def self.from_name?(name : String) : Encoding?
      case name
      when "utf-8"  then UTF8
      when "utf-16" then UTF16
      when "utf-32" then UTF32
      end
    end

    # Returns the protocol's name of the encoding.
    def protocol_name : String
      case self
      in .utf8?  then "utf-8"
      in .utf16? then "utf-16"
      in .utf32? then "utf-32"
      end
    end
  end

  # The text of a document with the byte offset each line starts at, converting between byte offsets, Tree-sitter
  # points and LSP positions. Lines end at `'\n'`.
  class Text
    getter string : String
    getter encoding : Encoding

    @starts : Array(Int32)

    def initialize(@string : String, @encoding : Encoding = :utf16)
      @starts = [0]
      @string.each_byte.with_index { |byte, index| @starts << index + 1 if byte === '\n' }
    end

    # Returns the number of lines; a final `'\n'` starts an empty last line.
    def line_count : Int32
      @starts.size
    end

    # Returns the byte offset where line *row* starts, the end of the text past the last line.
    def line_start(row : Int32) : Int32
      @starts[row]? || @string.bytesize
    end

    # Returns the byte offset where line *row* ends, before its `'\n'`.
    def line_end(row : Int32) : Int32
      next_start = @starts[row + 1]?
      next_start ? next_start - 1 : @string.bytesize
    end

    # Returns the text of line *row*, without its `'\n'`.
    def line(row : Int32) : String
      return "" unless 0 <= row < line_count
      @string.byte_slice(line_start(row), line_end(row) - line_start(row))
    end

    # Returns the row holding byte *byte*.
    def row(byte : Int32) : Int32
      ((0...@starts.size).bsearch { |index| @starts[index] > byte } || @starts.size) - 1
    end

    # Returns the Tree-sitter point of byte *byte*.
    def point(byte : Int32) : Point
      row = row(byte)
      Point.new(row, byte - @starts[row])
    end

    # Returns the byte offset of the Tree-sitter point *point*.
    def byte(point : Point) : Int32
      Math.min(line_start(point.row) + point.column, @string.bytesize)
    end

    # Returns the byte offset of the LSP position (*line*, *character*), clamped to the text and to the end of the
    # line; a position inside a character gives that character's start.
    def byte(line : Int32, character : Int32) : Int32
      return 0 if line < 0
      return @string.bytesize if line >= line_count
      start = line_start(line)
      stop = line_end(line)
      return Math.min(start + character, stop) if @encoding.utf8?
      units = 0
      index = start
      while index < stop && units < character
        size = char_size(@string.byte_at(index))
        units += @encoding.utf16? && size == 4 ? 2 : 1
        break if units > character
        index += size
      end
      Math.min(index, stop)
    end

    # Returns the byte offset of an LSP position object (`{"line": …, "character": …}`).
    def byte(position : JSON::Any) : Int32
      byte(position["line"].as_i, position["character"].as_i)
    end

    # Returns the LSP position of byte *byte* as `{line, character}`.
    def position(byte : Int32) : {Int32, Int32}
      byte = byte.clamp(0, @string.bytesize)
      row = row(byte)
      start = @starts[row]
      return {row, byte - start} if @encoding.utf8?
      units = 0
      index = start
      while index < byte
        size = char_size(@string.byte_at(index))
        units += @encoding.utf16? && size == 4 ? 2 : 1
        index += size
      end
      {row, units}
    end

    # Writes the LSP position of byte *byte*.
    def write_position(json : JSON::Builder, byte : Int32) : Nil
      line, character = position(byte)
      json.object do
        json.field "line", line
        json.field "character", character
      end
    end

    # Writes the LSP range of bytes *from* to *to*.
    def write_range(json : JSON::Builder, from : Int32, to : Int32) : Nil
      json.object do
        json.field("start") { write_position(json, from) }
        json.field("end") { write_position(json, to) }
      end
    end

    # Returns the text after replacing bytes *from* to *to* with *replacement*, and the Tree-sitter edit that
    # describes it.
    def replace(from : Int32, to : Int32, replacement : String) : {Text, Edit}
      from = from.clamp(0, @string.bytesize)
      to = to.clamp(from, @string.bytesize)
      string = String.build(@string.bytesize - (to - from) + replacement.bytesize) do |io|
        io.write(@string.to_slice[0, from])
        io << replacement
        io.write(@string.to_slice[to..])
      end
      start_point = point(from)
      newlines = replacement.count('\n')
      new_end_point = if newlines.zero?
                        Point.new(start_point.row, start_point.column + replacement.bytesize)
                      else
                        Point.new(start_point.row + newlines, replacement.bytesize - (replacement.rindex!('\n') + 1))
                      end
      edit = Edit.new(start_byte: from, old_end_byte: to, new_end_byte: from + replacement.bytesize,
        start_point: start_point, old_end_point: point(to), new_end_point: new_end_point)
      {Text.new(string, @encoding), edit}
    end

    private def char_size(byte : UInt8) : Int32
      if byte < 0x80 || byte < 0xC0
        1
      elsif byte < 0xE0
        2
      elsif byte < 0xF0
        3
      else
        4
      end
    end
  end
end
