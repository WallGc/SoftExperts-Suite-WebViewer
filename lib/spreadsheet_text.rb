require "cgi"
require "date"

# Texto de planilhas .xlsx/.xlsm por varredura direta do XML. Montar a árvore com REXML levava
# dezenas de segundos em listas mestras, e as células só formatadas estouravam o limite.
module SpreadsheetText
  DATE_FORMATS = [*14..22, *27..36, *45..47, *50..58].freeze
  NS = '(?:[\w.-]+:)?'.freeze
  ROW = %r{<#{NS}row\b[^>]*?(?:/>|>(.*?)</#{NS}row>)}m
  CELL = %r{<#{NS}c\b([^>]*?)(?:/>|>(.*?)</#{NS}c>)}m
  VALUE = %r{<#{NS}v\b[^>]*>(.*?)</#{NS}v>}m
  TEXT = %r{<#{NS}t\b[^>]*?(?:/>|>(.*?)</#{NS}t>)}m
  PHONETIC = %r{<#{NS}rPh\b.*?</#{NS}rPh>}m
  module_function

  # [texto, completo]. Para em limit caracteres, sem perder o que já foi lido.
  def extract(entries, limit:)
    parts = entries.transform_values { |body| body.dup.force_encoding("UTF-8").scrub }
    workbook = parts["xl/workbook.xml"].to_s
    strings = part(parts, "xl/sharedStrings.xml").scan(%r{<#{NS}si\b[^>]*?(?:/>|>(.*?)</#{NS}si>)}m).map { |body,| texts(body) }
    dates = date_styles(part(parts, "xl/styles.xml"))
    base = workbook.match?(/\bdate1904\s*=\s*["'](?:1|true)["']/) ? Date.new(1904, 1, 1) : Date.new(1899, 12, 30)
    output = +""
    sheets(parts, workbook).each do |title, name|
      output << "\n\n" unless output.empty?
      output << "[Planilha: #{title}]\n"
      part(parts, name).scan(ROW) do |body,|
        next unless body
        cells = body.scan(CELL).filter_map do |attributes, content|
          next unless content
          value = cell_value(attributes, content, strings, dates, base)
          "#{attributes[/\br\s*=\s*["']([A-Z]+\d+)["']/, 1]}: #{value}" unless value.strip.empty?
        end
        next if cells.empty?
        line = cells.join("\t")
        return [output, false] if output.size + line.size + 1 > limit
        output << line << "\n"
      end
    end
    [output, true]
  end

  def part(parts, name)
    body = parts[name].to_s
    raise "XML com DTD não é aceito." if body.match?(/<!DOCTYPE|<!ENTITY/i)
    body
  end

  # Na ordem das abas, com o nome que o usuário vê. Sem o índice, usa os nomes internos.
  def sheets(parts, workbook)
    targets = part(parts, "xl/_rels/workbook.xml.rels").scan(/<#{NS}Relationship\b[^>]*>/).to_h do |tag|
      [attribute(tag, "Id"), attribute(tag, "Target").to_s]
    end
    listed = part(parts, "xl/workbook.xml").scan(/<#{NS}sheet\b[^>]*>/).filter_map do |tag|
      target = targets[tag[/\b[\w.-]+:id\s*=\s*["']([^"']*)["']/, 1]] or next
      name = target.start_with?("/") ? target.delete_prefix("/") : "xl/#{target}"
      next unless parts.key?(name) && name.include?("worksheets/")
      hidden = attribute(tag, "state").to_s.downcase.include?("hidden") ? " (oculta)" : ""
      ["#{attribute(tag, 'name')}#{hidden}", name]
    end
    return listed unless listed.empty?
    parts.keys.grep(%r{\Axl/worksheets/sheet\d+\.xml\z}).sort_by { |name| name[/\d+/].to_i }.map { |name| [File.basename(name, ".xml"), name] }
  end

  def attribute(tag, name)
    value = tag[/\s#{name}\s*=\s*(?:"([^"]*)"|'([^']*)')/m, 1] || $2
    value && CGI.unescapeHTML(value)
  end

  def texts(body) = clean(body.to_s.gsub(PHONETIC, "").scan(TEXT).flatten.compact.join)

  # Quebras dentro da célula viram espaço: cada linha do texto é uma linha da planilha.
  def clean(text) = CGI.unescapeHTML(text).gsub(/_x000D_/i, " ").gsub(/[\r\n\t]+/, " ")

  def cell_value(attributes, content, strings, dates, base)
    type = attributes[/\bt\s*=\s*["'](\w+)["']/, 1]
    return texts(content) if type == "inlineStr"
    value = clean(content[VALUE, 1].to_s)
    case type
    when "s" then strings[value.to_i].to_s
    when "b" then value == "1" ? "VERDADEIRO" : "FALSO"
    when "str", "e", "d" then value
    else
      style = attributes[/\bs\s*=\s*["'](\d+)["']/, 1]
      style && dates[style.to_i] ? date(value, base) : value
    end
  end

  def date(value, base)
    serial = Float(value)
    return value if serial.negative? || serial > 2_958_465
    days, fraction = serial.divmod(1)
    seconds = (fraction * 86_400).round
    days, seconds = days + 1, 0 if seconds == 86_400
    time = format("%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    return time if days.zero?
    text = (base + days).iso8601
    seconds.zero? ? text : "#{text} #{time}"
  rescue ArgumentError
    value
  end

  # Índice do estilo da célula -> é data/hora?
  def date_styles(xml)
    custom = xml.scan(/<#{NS}numFmt\b[^>]*>/).to_h { |tag| [attribute(tag, "numFmtId").to_i, attribute(tag, "formatCode").to_s] }
    formats = xml[%r{<#{NS}cellXfs\b[^>]*>(.*?)</#{NS}cellXfs>}m, 1].to_s
    formats.scan(/<#{NS}xf\b[^>]*>/).map do |tag|
      id = attribute(tag, "numFmtId").to_i
      code = custom[id]
      code ? code.gsub(/"[^"]*"|\\.|\[[^\]]*\]|_./, "").match?(/[ymdhs]/i) : DATE_FORMATS.include?(id)
    end
  end
end
