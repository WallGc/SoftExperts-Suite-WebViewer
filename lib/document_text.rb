require "rexml/document"
require "rexml/xpath"
gem "ttfunk", "= 1.7.0"
gem "pdf-reader", "= 2.16.0"
require "pdf/reader"
require_relative "reader_archive"
require_relative "spreadsheet_text"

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

  def check_size(path)
    raise "Arquivo grande demais para extração." if File.size(path) > 64 * 1024 * 1024
  end

  # Texto de cada página; as digitalizadas vêm vazias.
  def pdf_pages(path)
    check_size(path)
    reader = PDF::Reader.new(path)
    raise "PDF com mais de 1000 páginas. Use um arquivo menor." if reader.page_count > 1000
    total = 0
    reader.pages.map do |page|
      text = page.text.encode("UTF-8", invalid: :replace, undef: :replace).delete("\u0000")
      raise "Texto excede o limite de leitura." if (total += text.size) > LIMIT
      text
    end
  end

  # Linhas com o termo (sem diferenciar acentos e maiúsculas), com a aba/página e, em planilhas,
  # a linha de títulos. Devolve [texto, ocorrências].
  def search(text, term)
    wanted = fold(term)
    output, count, section, header, best, seen, previous, sheet = +"", 0, nil, nil, 0, 0, nil, false
    text.each_line(chomp: true) do |line|
      if line.match?(/\A\[(?:Planilha: |Página \d)/)
        section, header, best, seen, previous, sheet = line, nil, 0, 0, nil, line.start_with?("[Planilha")
        next
      end
      header, best = line, line.count("\t") if sheet && (seen += 1) <= 15 && line.count("\t") > best
      if fold(line).include?(wanted)
        count += 1
        next if output.size > LIMIT
        output << "#{section}\n" if section
        output << "Títulos prováveis: #{header}\n" if section && header && header != line
        section = nil
        output << "#{previous}\n" if !sheet && previous && !fold(previous).include?(wanted)
        output << line << "\n"
      end
      previous = line unless line.strip.empty?
    end
    [output, count]
  end

  def fold(text) = text.unicode_normalize(:nfd).gsub(/\p{Mn}/, "").downcase

  def extract(path, limit: LIMIT)
    check_size(path)
    ext = File.extname(path).downcase
    text = case ext
           when ".pdf"
             pages = pdf_pages(path)
             raise NeedsOCR, "PDF sem texto extraível. É necessário reconhecimento de texto (OCR)." if pages.all? { |page| page.strip.empty? }
             pages.each_with_index.map { |page, index| "\n[Página #{index + 1}]\n#{page}\n" }.join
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
               content, complete = SpreadsheetText.extract(entries, limit: limit - 200)
               complete ? content : "#{content}\n[Planilha maior que o limite de leitura: as linhas seguintes não foram extraídas. Use busca para localizar um registro.]"
             end
           when ".txt", ".csv", ".tsv"
             bytes = File.binread(path)
             bytes.force_encoding("UTF-8").valid_encoding? ? bytes : bytes.force_encoding("Windows-1252").encode("UTF-8", invalid: :replace, undef: :replace)
           else raise "Formato #{ext} ainda não tem extração de texto."
           end
    raise "Texto excede o limite de leitura." if text.size > limit
    text.encode("UTF-8", invalid: :replace, undef: :replace).delete("\u0000")
  end
end
