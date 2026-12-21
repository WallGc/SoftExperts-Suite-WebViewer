require "cgi"
require "json"
require "uri"
require_relative "dc010_engine"
require_relative "suite_html"

module DC010
  # Lê os dados de um workflow pela tela "Abrir dados" da WF022 (typeScreen=1, somente visualização).
  # Não abre a atividade para execução, não salva, não envia arquivos e não executa JavaScript.
  class WorkflowReader
    MAX_FORMS, MAX_GRIDS, MAX_FILES, MAX_LISTS = 10, 40, 300, 40
    GRID = /efms_grid\.php\?[^"'\s<>\\]+/i
    TEMP = %r{\A/se/(?:v\d+/)?temp/[^/]}

    # capture: ->(nome, conteúdo), só no mapeamento (--map-workflow)
    def initialize(fetch:, log:, capture: nil)
      @fetch, @log, @capture = fetch, log, capture
    end

    # { formularios: [{titulo, texto}], arquivos: [{nome, origem, ...}], avisos: [...] }
    def read(oid, prefix:, cookies:)
      @base, @cookies, @step = base_url(prefix), cookies, 0
      fail_reader("identificação do workflow") unless oid.to_s.match?(/\A[0-9a-f]{1,40}\z/i)
      @files, @notes = [], []
      page("dados", "workflow/wf_gen_instance/wf_gen_instance_data.php", form: { "oid" => oid.to_s, "typeScreen" => "1" })
      query = { oid: oid, typeScreen: 1, classPath: "workflow/wf_instance/class.wf_workflow_data.inc", cdprod: 39,
        key: "instance", className: "wf_workflow_data", idProcess: oid }
      main = page("workflow", "workflow/wf_task/task_open_activity.php?#{URI.encode_www_form(query)}")
      forms = partial("os formulários") { read_forms(main) } || []
      partial("a aba Anexo") { read_attachments(main) }
      { formularios: forms, arquivos: @files.first(MAX_FILES), avisos: @notes }
    end

    # Pede ao Suite a cópia de leitura e devolve [url, nome]. É o mesmo pedido do clique no anexo.
    def file_url(file, prefix:, cookies:)
      @base, @cookies, @step = base_url(prefix), cookies, 0
      if file[:blob]
        target = page("arquivo", "form/efms_exec_html/efms_gnfile_view_file.php?#{URI.encode_www_form(oidseblob: file[:blob])}", form: {}).strip
      else
        query = { attachmentcode: file[:code], fgremoteserver: file[:remote], fgsavetocur: file[:current], cdprod: file[:cdprod] }
        data = parse_json(page("arquivo", "/se/generic/gn_attachment/2.0/downloadAttach.php?#{URI.encode_www_form(query)}"))
        target = Array(data["url"]).first.to_s if data.is_a?(Hash) && data["success"] != false
      end
      unavailable if target.to_s.empty? || target == "-1" || target.size > 2000
      uri = internal(target.tr("\\", "/").gsub(" ", "%20"), URI.join(@base, "form/efms_exec_html/"))
      unavailable unless uri.path.match?(TEMP) && !uri.path.include?("..")
      [uri.to_s, file[:nome]]
    end

    private

    def base_url(prefix)
      uri = URI(prefix.to_s)
      path = uri.path.to_s[%r{\A/se/v\d+/}] or fail_reader("versão das páginas")
      uri.path, uri.query = path, nil
      uri.to_s
    end

    # Uma parte indisponível não impede as demais; sessão expirada ou negada, sim.
    def partial(name)
      yield
    rescue Failure => error
      raise unless error.state == "active"
      @notes << "Não foi possível ler #{name}: #{error.message}"
      nil
    end

    def read_forms(main)
      labels = main.scan(/href\s*=\s*["']#form_([0-9a-f]{32})["'][^>]*>(.*?)<\/a>/mi).to_h { |id, text| [id, SuiteHtml.text(text)] }
      tokens = form_tokens(main)
      fail_reader("formulário não localizado na tela") if tokens.empty?
      tokens.first(MAX_FORMS).each_with_index.filter_map do |(id, token), index|
        title = labels[id].to_s
        title = labels.size == tokens.size ? labels.values[index].to_s : "Formulário #{index + 1}" if title.empty?
        partial("o formulário #{title}") do
          html = page("formulario-#{index + 1}", "form/efms_exec_html/form_application.php",
            form: { "ZOOM" => token, "countersign_verification" => "", "countersign_reason" => "" })
          { titulo: title, texto: form_text(html, title) }
        end
      end
    end

    # O token ZOOM de cada formulário vem num campo oculto ou no script da página do workflow.
    def form_tokens(html)
      found = html.scan(/<form\b((?:"[^"]*"|'[^']*'|[^>"'])*)>(.*?)<\/form>/mi).filter_map do |attrs, body|
        token = SuiteHtml.inputs(body).find { |input| input["name"] == "ZOOM" }&.fetch("value", "").to_s
        [SuiteHtml.attributes(attrs).values.join(" ")[/form_([0-9a-f]{32})/, 1], token] if token.size > 100
      end
      if found.empty?
        found = SuiteHtml.inputs(html).select { |input| input["name"] == "ZOOM" && input["value"].to_s.size > 100 }.map { |input| [nil, input["value"]] }
      end
      if found.empty?
        # Param.push({name:'ZOOM', value: '...'}) dentro de load_iframe_frame_form_<id>()
        html.scan(/ZOOM\\?["']?\s*[,:=]\s*(?:["']?value["']?\s*[:=]\s*)?\\?["']((?:[^"'\\]|\\\/|\\u[0-9a-f]{4}){100,})/i) do |(token)|
          found << [$~.pre_match.scan(/form_([0-9a-f]{32})/).last&.first, script_text(token)]
        end
      end
      found.uniq(&:last)
    end

    def form_text(html, title)
      html = fill_lists(html, title)
      placed = {}
      table = lambda do |source|
        source = CGI.unescapeHTML(source.to_s)[GRID]
        next "" if !source || placed.key?(source) || placed.size >= MAX_GRIDS
        placed[source] = true
        partial("uma tabela do formulário #{title}") { grid_text(source, title) } || "[Tabela não disponível]"
      end
      text = SuiteHtml.text(html, on_file: ->(id, name) { form_file(id, name, title) }, on_frame: table)
      # Tabelas cujo quadro é criado por script entram no fim do formulário.
      CGI.unescapeHTML(html).scan(GRID).uniq.each { |source| text << "\n#{table.call(source)}" unless placed.key?(source) }
      text.strip
    end

    # Nos campos de lista a página traz só o código da opção escolhida; o texto vem da mesma consulta que a tela faz.
    def fill_lists(html, title)
      chosen = html.scan(/comboList\[(\d+)\]\.optionselected\s*=\s*'([0-9a-f]{32})'/i).to_h
      lists, values = {}, {}
      html.scan(/comboList\[(\d+)\]\s*=\s*new comboRelation\(\s*'1'\s*,\s*'([0-9a-f]{32})'\s*,\s*'(\w+)'\s*,\s*'(\w+)'\s*,\s*'(\d+)'/i) do |index, id, column, entity, status|
        option = chosen[index] or next
        key = [column, entity]
        unless lists.key?(key)
          next values[id] = nil if lists.size >= MAX_LISTS
          query = { colentity: column, nmentity: entity, oid_combo: id, fgstatus: status, oidrelationship: "" }
          lists[key] = partial("um campo de lista do formulário #{title}") { page("lista", "form/efms_exec_html/form_combobox_rpc.php?#{URI.encode_www_form(query)}", form: {}) }.to_s
        end
        values[id] = option_text(lists[key], option)
      end
      html.gsub(/<div\b[^>]*\bid="oidzoom_([0-9a-f]{32})_loading"[^>]*>[^<]*<\/div>/i) do
        id = $1
        next "" unless values.key?(id)
        CGI.escapeHTML(values[id] || "[opção preenchida; texto não disponível]")
      end
    end

    # Resposta em literal de script: [campo, [{oid, value, fgenabled}, ...]]. Só é pesquisada, nunca executada.
    def option_text(source, option)
      item = source.scan(/\{[^{}]*\}/).find { |text| text.match?(/["']?\boid["']?\s*:\s*["']#{option}["']/i) } or return
      value = item[/["']?\bvalue["']?\s*:\s*"((?:[^"\\]|\\.)*)"/, 1] || item[/["']?\bvalue["']?\s*:\s*'((?:[^'\\]|\\.)*)'/, 1] or return
      CGI.unescapeHTML(script_text(value).gsub(/\\(.)/, '\1')).strip
    end

    def grid_text(source, title)
      html = page("tabela", "form/efms_exec_html/#{source}")
      rows = SuiteHtml.text(html, on_file: ->(id, name) { form_file(id, name, title) }, table: true)
      rows.empty? ? "[Tabela sem registros]" : "[Tabela]\n#{rows}\n[Fim da tabela]"
    end

    def form_file(id, name, title)
      name = "arquivo" if name.empty?
      add_file(nome: name, origem: "Formulário: #{title}", blob: id)
      " [Anexo do formulário: #{name}] "
    end

    def add_file(**file)
      @files << file unless @files.any? { |known| known.values_at(:blob, :code) == file.values_at(:blob, :code) }
    end

    def read_attachments(main)
      source = CGI.unescapeHTML(main)[/task_attachment\.php\?[^"'\s<>\\]+/] or fail_reader("aba não localizada na tela")
      tab = page("anexos-aba", "workflow/wf_task/#{source}")
      list = script_text(CGI.unescapeHTML(tab))[%r{attachment_list\.php\?[^"'\s<>\\]+}] or fail_reader("lista de anexos não localizada")
      # A tela completa o endereço por script: fgtype=4 é "Todos os níveis" (inclui subprocessos).
      list += "&fgtype=4" unless list.include?("&fgtype=")
      list += "&view=1" unless list.match?(/&view=/)
      visited = []
      body = page("anexos-lista", "generic/gn_attachment/#{list}", form: { "option" => "on" }, trace: visited)
      target = visited.reverse.find { |url| url.include?("reactor.php?") } || CGI.unescapeHTML(body)[/reactor\.php\?[^"'\s<>\\]+/]
      fail_reader("grade de anexos não localizada") unless target
      # Parâmetro repetido: vale o último, na posição do primeiro (como a tela monta).
      parameters = URI.decode_www_form(target.split("?", 2).last).to_h
      fail_reader("grade de anexos fora do modo de visualização") unless parameters["view"] == "1"
      offset = 0
      loop do
        rows = attachment_rows(parse_json(page("anexos-grade",
          "/se/generic/rest/genAttachmentGrid.php?offset=#{offset}&field=NMATTACHMENT&order=ASC&quantity=100", json: grid_filters(parameters))))
        rows.each { |row| add_file(**attachment(row, parameters["cdprod"])) }
        offset += 100
        break if rows.size < 100 || offset >= MAX_FILES
      end
    end

    def grid_filters(parameters)
      known = parameters.map do |field, value|
        { field: field, filter: [value.match?(/\A\d{1,15}\z/) ? { operator: "eq", value: value.to_i } : { operator: "lk", value: value }] }
      end
      [{ field: "getToken", filter: [{ operator: "eq" }] }, *known,
        { field: "extraCols", filter: [{ operator: "eq" }] }, { field: "gridName", filter: [{ operator: "lk", value: "genAttachmentGrid" }] },
        { field: "primaryKey", filter: [{ operator: "lk", value: "attachmentcode" }] }, { field: "showPagination", filter: [{ operator: "eq", value: true }] }]
    end

    # Linhas da grade, em qualquer nível da resposta, reconhecidas pela chave do anexo.
    def attachment_rows(value, depth = 0)
      return [] if depth > 6
      return value.flat_map { |item| attachment_rows(item, depth + 1) } if value.is_a?(Array)
      return [] unless value.is_a?(Hash)
      row = value.transform_keys { |key| key.to_s.downcase }
      return [row] if row["attachmentcode"].is_a?(String) && !row["attachmentcode"].empty?
      value.values.flat_map { |item| attachment_rows(item, depth + 1) }
    end

    def attachment(row, cdprod)
      name = SuiteHtml.text((row["nmfile"] || row["nmattachment"]).to_s).tr("\\", "/").split("/").last.to_s
      { nome: name.empty? ? "arquivo" : name, origem: "Aba Anexo", descricao: SuiteHtml.text(row["nmattachment"].to_s),
        atividade: SuiteHtml.text(row["nmstruct"].to_s), code: row["attachmentcode"], remote: row["fgremoteserver"].to_s,
        current: row.fetch("fgsavetocur", 1).to_s, cdprod: cdprod.to_s }
    end

    # Endereços e tokens escritos em script trazem / e & escapados.
    def script_text(text)
      text.gsub(/\\u([0-9a-f]{4})/i) { [$1.hex].pack("U") }.gsub("\\/", "/")
    end

    def page(name, path, form: nil, json: nil, trace: nil)
      url = internal(path, @base).to_s
      response = @fetch.call(url, cookie: @cookies.call(url), form: form, json: json, trace: trace, page: true)
      body = SuiteHtml.decode(response)
      @step += 1
      @log.call("workflow #{@step}: #{name}; #{body.bytesize} bytes")
      @capture&.call(format("%02d-%s", @step, name), body)
      body
    end

    def internal(path, base)
      uri, origin = URI.join(base.to_s, path), URI(@base)
      unless [uri.scheme, uri.host, uri.port] == [origin.scheme, origin.host, origin.port] && !uri.userinfo && uri.path.start_with?("/se/")
        raise Failure.new("INVALID_SERVER", "O leitor tentou acessar um endereço fora do SE Suite.", state: "active")
      end
      uri
    rescue URI::Error
      fail_reader("endereço inválido")
    end

    def parse_json(body)
      JSON.parse(body.delete_prefix("\uFEFF"))
    rescue JSON::ParserError
      fail_reader("resposta JSON inválida")
    end

    def unavailable = raise(Failure.new("FILE_UNAVAILABLE", "O SE Suite não disponibilizou o anexo.", state: "active"))

    def fail_reader(stage)
      @log.call("workflow: falha: #{stage}")
      raise Failure.new("READER_NOT_READY", "Não foi possível concluir a leitura do workflow (#{stage}).", state: "active")
    end
  end
end
