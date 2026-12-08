# spec/text_spec.cr

require "./spec_helper"

describe TreeSitter::LSP::Text do
  string = "a😀é\nxy"

  it "converts UTF-16 positions to bytes and back" do
    text = TreeSitter::LSP::Text.new(string, :utf16)
    text.byte(0, 3).should eq(5) # after the surrogate pair
    text.byte(0, 4).should eq(7)
    text.position(7).should eq({0, 4})
    text.byte(1, 1).should eq(9)
  end

  it "counts code points in UTF-32 and bytes in UTF-8" do
    TreeSitter::LSP::Text.new(string, :utf32).byte(0, 2).should eq(5)
    TreeSitter::LSP::Text.new(string, :utf8).position(5).should eq({0, 5})
  end

  it "clamps a character past the end of a line to its end" do
    TreeSitter::LSP::Text.new(string).byte(1, 99).should eq(string.bytesize)
  end

  it "replaces a range and returns the matching edit" do
    text, edit = TreeSitter::LSP::Text.new(string).replace(8, 9, "XYZ\n")
    text.string.should eq("a😀é\nXYZ\ny")
    edit.start_byte.should eq(8)
    edit.old_end_byte.should eq(9)
    edit.new_end_byte.should eq(12)
    edit.new_end_point.should eq(TreeSitter::Point.new(2, 0))
  end
end
