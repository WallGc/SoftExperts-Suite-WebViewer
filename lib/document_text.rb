require "rexml/document"
require "rexml/xpath"
gem "ttfunk", "= 1.7.0"
gem "pdf-reader", "= 2.16.0"
require "pdf/reader"
require_relative "reader_archive"

# Text extraction only: macros, formulas, hyperlinks and embedded objects never execute.
module DocumentText
  class NeedsOCR < StandardError; end
  LIMIT = 2_000_000
  module_function

  def xml(bytes)
    raise "XML com DTD não é aceito." if bytes.match?(/<!DOCTYPE|<!ENTITY/i)
    REXML::Document.new(bytes)
  end

  def texts(element, xpath)
    REXML::XPath.match(element, xpath).map { |node| node.text.to_s }.join
  end

  def extract(path)
    raise "Arquivo grande demais para extração." if File.size(path) > 64 * 1024 * 1024
    ext = File.extname(path).downcase
    text = case ext
           when ".pdf"
             reader = PDF::Reader.new(path)
             raise "PDF com mais de 1000 páginas. Use um arquivo menor." if reader.page_count > 1000
             result = +""
             reader.pages.each_with_index do |page, index|
               result << "\n[Página #{index + 1}]\n#{page.text}\n"
               raise "Texto excede o limite de leitura." if result.size > LIMIT
             end
             raise NeedsOCR, "PDF sem texto extraível. É necessário reconhecimento de texto (OCR)." if result.gsub(/\[Página \d+\]/, "").strip.empty?
             result
           when ".docx", ".docm", ".xlsx", ".xlsm", ".pptx", ".pptm"
             entries = ReaderArchive.entries(File.binread(path)).to_h { |entry| [entry[:name], entry[:body]] }
             if ext.start_with?(".doc")
               %w[word/document.xml word/footnotes.xml word/endnotes.xml].filter_map do |name|
                 next unless entries[name]
                 REXML::XPath.match(xml(entries[name]), "//*[local-name()='p']").map { |p| texts(p, ".//*[local-name()='t']") }.join("\n")
               end.join("\n")
             elsif ext.start_with?(".ppt")
               entries.keys.grep(%r{\Appt/slides/slide\d+\.xml\z}).sort_by { |name| name[/\d+/].to_i }.map do |name|
                 texts(xml(entries[name]), "//*[local-name()='t']")
               end.join("\n\n")
             else
               strings = entries["xl/sharedStrings.xml"] ? REXML::XPath.match(xml(entries["xl/sharedStrings.xml"]), "//*[local-name()='si']").map { |si| texts(si, ".//*[local-name()='t']") } : []
               entries.keys.grep(%r{\Axl/worksheets/sheet\d+\.xml\z}).sort_by { |name| name[/\d+/].to_i }.map do |name|
                 lines = REXML::XPath.match(xml(entries[name]), "//*[local-name()='row']").map do |row|
                   REXML::XPath.match(row, "./*[local-name()='c']").map do |cell|
                     value = texts(cell, "./*[local-name()='v']")
                     value = strings[value.to_i].to_s if cell.attributes["t"] == "s"
                     value = texts(cell, ".//*[local-name()='t']") if cell.attributes["t"] == "inlineStr"
                     "#{cell.attributes['r']}: #{value}"
                   end.join("\t")
                 end
                 "[#{name}]\n#{lines.join("\n")}"
               end.join("\n\n")
             end
           when ".txt", ".csv", ".tsv"
             bytes = File.binread(path)
             bytes.force_encoding("UTF-8").valid_encoding? ? bytes : bytes.force_encoding("Windows-1252").encode("UTF-8", invalid: :replace, undef: :replace)
           else raise "Formato #{ext} ainda não tem extração de texto."
           end
    raise "Texto excede o limite de leitura." if text.size > LIMIT
    text.encode("UTF-8", invalid: :replace, undef: :replace).delete("\u0000")
  end
end
