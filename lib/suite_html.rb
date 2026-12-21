require "cgi"

# Converte páginas do Suite em texto, com o valor dos campos no lugar em que aparecem.
# Não executa scripts nem envia formulários.
module SuiteHtml
  ATTRS = /([a-zA-Z_:][\w:.-]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?/m
  TOKEN = %r{<!--.*?-->|<![a-z][^>]*>|<(script|style|noscript|svg|head)\b.*?</\1\s*>|<(textarea)\b((?:"[^"]*"|'[^']*'|[^>"'])*)>(.*?)</textarea\s*>|<(select)\b((?:"[^"]*"|'[^']*'|[^>"'])*)>(.*?)</select\s*>|<(/?)([a-z][\w:-]*)((?:"[^"]*"|'[^']*'|[^>"'])*)>|([^<]+|<)}mi
  LINES = %w[p div tr table br li ul ol h1 h2 h3 h4 h5 h6 fieldset legend section].freeze
  FILE = /viewEletronicFile\(\s*\\?['"]([0-9a-f]{16,64})/i
  module_function

  def decode(response)
    charset = response["content-type"].to_s[/charset\s*=\s*"?([\w-]+)/i, 1] || "UTF-8"
    charset = "Windows-1252" if charset.match?(/\Aiso-8859-1\z/i) # como o navegador
    response.body.to_s.dup.force_encoding(charset).encode("UTF-8", invalid: :replace, undef: :replace)
  rescue ArgumentError
    response.body.to_s.dup.force_encoding("UTF-8").scrub
  end

  def attributes(text)
    text.to_s.scan(ATTRS).to_h { |name, a, b, c| [name.downcase, CGI.unescapeHTML(a || b || c || "")] }
  end

  def inputs(html)
    html.scan(/<input\b((?:"[^"]*"|'[^']*'|[^>"'])*)>/mi).map { |body,| attributes(body) }
  end

  # on_file: ->(id, nome) { marcador }; on_frame: ->(src) { texto }
  # table: uma linha de texto por linha da tabela, com as células vazias na posição delas.
  def text(html, on_file: nil, on_frame: nil, table: false)
    breaks = table ? %w[tr table] : LINES
    output = +""
    file = nil
    html.scan(TOKEN) do |_, textarea, _, area, select, _, options, close, name, body, plain|
      if textarea
        output << " #{plain_text(CGI.unescapeHTML(area))} "
      elsif select
        output << " #{selected(options)} "
      elsif plain
        (file ? file[:name] : output) << CGI.unescapeHTML(plain).gsub(/[[:space:]]+/, " ")
      elsif name
        name = name.downcase
        if name == "a" && !close.empty? && file
          output << on_file.call(file[:id], file[:name].strip)
          file = nil
        elsif !close.empty?
          output << (breaks.include?(name) ? "\n" : " ") if LINES.include?(name)
          output << "\t" if %w[td th].include?(name)
        else
          attrs = attributes(body)
          case name
          when "a"
            id = attrs.values_at("href", "onclick").compact.join(" ")[FILE, 1]
            file = { id: id, name: +"" } if id && on_file
          when "input" then output << field(attrs)
          when "iframe" then output << "\n#{on_frame.call(attrs['src'])}\n" if on_frame && attrs["src"]
          else output << (breaks.include?(name) ? "\n" : " ") if LINES.include?(name)
          end
        end
      end
    end
    output << on_file.call(file[:id], file[:name].strip) if file
    tidy(output, table)
  end

  def field(attrs)
    case attrs.fetch("type", "text").downcase
    when "hidden", "button", "submit", "reset", "image", "file", "password" then ""
    when "checkbox", "radio" then attrs.key?("checked") ? " [x] " : " [ ] "
    else " #{attrs['value']} "
    end
  end

  def selected(options)
    options.scan(%r{<option\b((?:"[^"]*"|'[^']*'|[^>"'])*)>(.*?)(?=</option|<option|\z)}mi)
      .filter_map { |attrs, label| plain_text(CGI.unescapeHTML(label)) if attributes(attrs).key?("selected") }.join(", ")
  end

  # Campo de texto rico guarda HTML escapado dentro do textarea.
  def plain_text(value)
    return value unless value.match?(%r{</?[a-z][^>]*>}i)
    CGI.unescapeHTML(value.gsub(%r{<(?:br|/p|/div|/li|/tr)\b[^>]*>}i, "\n").gsub(/<[^>]*>/, ""))
  end

  def tidy(text, table = false)
    text.gsub("&nbsp;", " ").tr("\u00A0", " ").lines.filter_map do |line|
      line = line.gsub(table ? / *\t */ : / *\t[ \t]*/, " | ").gsub(/ {2,}/, " ").strip.gsub(/(?: ?\| ?)+\z/, "")
      line = line.gsub(/\A[ |]+/, "") unless table
      line unless line.empty?
    end.join("\n")
  end
end
