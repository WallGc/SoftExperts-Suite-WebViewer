require "cgi"
require "json"
require "uri"
require_relative "dc010_engine"
require_relative "exe_trace"

module DC010
  # Adapta apenas os fluxos de leitura do Suite 3.0. Não executa JavaScript da página.
  class Reader
    CONFIG_KEYS = %w[resource cdisosystem permission action cddocument cdrevision fglanguage viewTranslatedFile
      timeout cduser type_screen cdprod toolbar drawer selectFile cdcomplexfilecont cdcomplexfilestruc cdeletronicfilecfg].freeze
    FORM_KEYS = %w[cddocument cdrevision watermark full_path cdfile nmtitle action auditUrl fglanguage parmPHPserver].freeze
    PDF_KEYS = %w[full_path cdfile converted nosession cdrevision cddocument save_permission print_permission fglanguage].freeze

    AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) SESuiteWebViewer"

    def initialize(fetch:, log:)
      @fetch, @log = fetch, log
    end

    # Mesmo pedido do botão "Imprimir arquivo eletrônico": o Suite entrega um pacote com os originais.
    # Quem decide se o usuário pode é o servidor, que só monta o lançador para um navegador do Windows.
    def print_package(url, record, cookies:)
      uri = URI.join(url, url.to_s[%r{/se/v\d+/}].to_s + "document/dc_view_document/docvariable_eletronic_file.php")
      uri.query = URI.encode_www_form(cddocument: record["cdDocument"], print_document: 1)
      response = request(uri, cookies, agent: AGENT)
      jnlp = launcher(decode_html(response)) if response["content-type"].to_s.include?("html")
      jnlp or raise Failure.new("DOWNLOAD_UNAVAILABLE", "O SE Suite não liberou o arquivo original deste documento. Verifique se a opção Imprimir arquivo eletrônico está disponível para você.", state: "active")
    end

    def resolve(url, record, cookies:, listing: false, index: 0)
      original, current, selected_record = URI(url), URI(url), record
      selected = false
      form = nil
      seen = {}
      8.times do
        key = [current.to_s, form]
        fail_reader("ciclo de navegação") if seen[key]
        seen[key] = true
        response = request(current, cookies, form: form)
        form = nil
        unless response["content-type"].to_s.include?("html")
          return { response: response, record: selected_record, index: selected ? 0 : index }
        end
        html = decode_html(response)
        if (jnlp = launcher(html))
          return { jnlp: jnlp, record: selected_record, index: selected ? 0 : index }
        end
        if (config = selector_config(html))
          validate_identity(config, record)
          fail_reader("seleção repetida") if selected
          files = list_files(config, current, cookies)
          @log.call("seletor: #{files.size} arquivo(s)")
          return { files: files } if listing
          file = files[index] or raise Failure.new("INVALID_ARGUMENT", "Arquivo não encontrado no documento.", state: "active")
          params = URI.decode_www_form(original.query.to_s).to_h.merge("cdfile" => file[:cdfile], "cdcomplexfilecont" => file[:container])
          current = original.dup
          current.query = URI.encode_www_form(params)
          selected_record = record.merge("nmFile" => file[:name])
          selected = true
          next
        end
        if (target = html[/\burlForm\s*=\s*(['"])(.*?)\1/, 2]) && html.match?(/getElementById\(['"]fmopen['"]\)/)
          current = internal_url(current, CGI.unescapeHTML(target))
          unless current.path.match?(%r{\A/se/(?:v\d+/)?document/webviewer/webviewer\.php\z})
            fail_reader("formulário desconhecido")
          end
          form = form_fields(html).slice(*FORM_KEYS)
          validate_identity(form, record)
          fail_reader("formulário incompleto") unless form["full_path"] && form["cdfile"]
          next
        end
        if (fields = pdf_fields(html))
          validate_identity(fields, record)
          unless current.path.match?(%r{\A/se/(?:v\d+/)?document/webviewer/webviewer\.php\z})
            fail_reader("origem do PDF desconhecida")
          end
          rpc = internal_url(current, "../dc_document/document_rpc.php")
          data = json_response(request(rpc, cookies, form: fields))
          unless data.is_a?(Hash) && data["fileurl"].is_a?(String) && !data.key?("error")
            raise Failure.new("FILE_UNAVAILABLE", "O leitor do SE Suite não disponibilizou o PDF selecionado.", state: "active")
          end
          current = internal_url(current, data["fileurl"])
          next
        end
        popup = html[/\b(?:openWindow|window\.open)\s*\(\s*(['"])(.*?)\1/, 2]
        if popup
          current = internal_url(current, CGI.unescapeHTML(popup))
          fail_reader("destino desconhecido") unless current.path == original.path
          validate_identity(URI.decode_www_form(current.query.to_s).to_h, record)
          next
        end
        fail_reader("página não reconhecida")
      end
      fail_reader("limite de navegação")
    end

    private

    def request(uri, cookies, form: nil, agent: nil)
      response = @fetch.call(uri.to_s, cookie: cookies.call(uri.to_s), **{ form: form, agent: agent }.compact)
      @log.call("#{form ? 'POST' : 'GET'} #{uri.path} HTTP #{response.code}; #{response.body.to_s.bytesize} bytes")
      response
    end

    def decode_html(response)
      fail_reader("página muito grande") if response.body.to_s.bytesize > 1024 * 1024
      charset = response["content-type"].to_s[/charset\s*=\s*([\w-]+)/i, 1] || "UTF-8"
      response.body.to_s.dup.force_encoding(charset).encode("UTF-8", invalid: :replace, undef: :replace)
    rescue ArgumentError
      fail_reader("codificação inválida")
    end

    def launcher(html)
      body = CGI.unescapeHTML(html.gsub('\\/', '/'))
      body[%r{https?://[^\s'"<>]+\.jnlp(?:\?[^\s'"<>]*)?}i] ||
        ExeTrace.jnlp_from(body[/((?:sesuite-file-net|urigeneric|seged|softexpert):[^\s'"<>]+)/i, 1]) ||
        ExeTrace.jnlp_from(body)
    end

    def selector_config(html)
      text = html[/ReactLoader\.load\(\s*['"]document\/ElectronicFilePage['"]\s*,\s*document\.getElementById\([^)]*\)\s*,\s*(\{[^\r\n]+\})\s*\)\s*;/, 1]
      return unless text
      config = JSON.parse(text)
      config.is_a?(Hash) ? config.slice(*CONFIG_KEYS) : fail_reader("configuração inválida")
    rescue JSON::ParserError
      fail_reader("configuração inválida")
    end

    def list_files(config, current, cookies)
      unless config["cdcomplexfilecont"].to_s.match?(/\A\d+\z/)
        fail_reader("identificação do seletor ausente")
      end
      tree = current.dup
      tree.path = tree.path.sub(%r{\A/se/v\d+/}, "/se/").sub(/view_eletronic_file\.php\z/, "simple_electronic_file_tree.php")
      tree.query = URI.encode_www_form(config.transform_values { |value| value.is_a?(Hash) || value.is_a?(Array) ? JSON.generate(value) : value })
      rows = json_response(request(tree, cookies))
      fail_reader("lista de arquivos inválida") unless rows.is_a?(Array)
      result = []
      visit = lambda do |nodes, depth|
        fail_reader("lista de arquivos muito grande") if depth > 20 || result.size > 1000
        nodes.each do |node|
          next unless node.is_a?(Hash)
          file = node["object"]
          if file.is_a?(Hash) && file["cdfile"].to_s.match?(/\A\d+\z/)
            ext = ".#{file['extension'].to_s.delete_prefix('.').downcase}"
            if ext.match?(/\A\.[a-z0-9]{1,8}\z/) && !%w[.ini .exp].include?(ext)
              container = file["cdcomplexfilecont"].to_s
              fail_reader("identificação do arquivo inválida") unless container.match?(/\A\d+\z/)
              name = file["nmfile"].to_s.tr("\\", "/").split("/").last.to_s
              name = "arquivo-#{result.size}#{ext}" if name.empty?
              name += ext unless File.extname(name).downcase == ext
              fail_reader("lista de arquivos muito grande") if result.size >= 1000
              result << { name: name, ext: ext, size: [file["bnsize"].to_i, 0].max, cdfile: file["cdfile"].to_s, container: container }
            end
          end
          visit.call(node["items"], depth + 1) if node["items"].is_a?(Array)
        end
      end
      visit.call(rows, 0)
      result.uniq! { |file| [file[:cdfile], file[:container]] }
      fail_reader("lista de arquivos vazia") if result.empty?
      result
    end

    def form_fields(html)
      html.scan(/<input\b[^>]*>/i).each_with_object({}) do |tag, fields|
        attrs = tag.scan(/([a-zA-Z][\w-]*)\s*=\s*(['"])(.*?)\2/m).to_h { |key, _, value| [key.downcase, CGI.unescapeHTML(value)] }
        fields[attrs["name"]] = attrs.fetch("value", "") if attrs["name"] && attrs["type"].to_s.downcase == "hidden"
      end
    end

    def pdf_fields(html)
      fragment = html[/data:\s*\{\s*getHTML5File:\s*1,([\s\S]*?)\n\s*\}/, 1]
      return unless fragment
      fields = fragment.scan(/\b(\w+)\s*:\s*(?:'([^']*)'|"([^"]*)"|(\d+))/).to_h { |key, a, b, c| [key, a || b || c] }.slice(*PDF_KEYS)
      fail_reader("parâmetros do PDF incompletos") unless fields["full_path"] && fields["cdfile"]
      fields.merge("getHTML5File" => "1")
    end

    def internal_url(current, target)
      uri = URI.join(current, target)
      unless uri.scheme == current.scheme && uri.host == current.host && uri.port == current.port && !uri.userinfo
        raise Failure.new("INVALID_SERVER", "O leitor tentou acessar um endereço fora do SE Suite.", state: "active")
      end
      uri
    rescue URI::InvalidURIError
      fail_reader("endereço inválido")
    end

    def validate_identity(values, record)
      unless values["cddocument"].to_s == record["cdDocument"].to_s && values["cdrevision"].to_s == record["cdRevision"].to_s
        fail_reader("documento ou revisão divergente")
      end
      if values.key?("action") && values["action"].to_s != "4"
        fail_reader("ação diferente de leitura")
      end
      if values.key?("permission") && values["permission"].to_s != "2"
        fail_reader("permissão diferente de leitura")
      end
    end

    def json_response(response)
      JSON.parse(response.body.to_s)
    rescue JSON::ParserError
      fail_reader("resposta JSON inválida")
    end

    def fail_reader(stage)
      @log.call("falha: #{stage}")
      raise Failure.new("READER_NOT_READY", "Não foi possível concluir a leitura pelo SE Suite (#{stage}).", state: "active")
    end
  end
end
