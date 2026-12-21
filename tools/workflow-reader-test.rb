require "minitest/autorun"
require "tmpdir"
require "zlib"
require_relative "../lib/dc010_documents"
require_relative "../lib/mcp_server"

# Páginas fictícias, com a estrutura de navegação observada na tela "Abrir dados" da WF022.
class WorkflowReaderTest < Minitest::Test
  ORIGIN = "https://suite.test"
  FORM, IMPACT = "a" * 32, "b" * 32
  BLOB, GRID_BLOB = "c" * 32, "d" * 32
  TOKEN = "T0ken%2F" * 20
  GRID = "efms_grid.php?oidstructform=1&amp;oidentityreg=2&amp;fgread=1"

  def setup
    @calls, @logs = [], []
    @rows = [{ "cdDocument" => 1, "idObject" => "40993", "idProcess" => "CM 001-26", "nmProcess" => "Mudança de método", "fgStatus" => 1 }]
    @related = [{ "idObject" => "41105", "idProcess" => "IMPACTO 002-26", "nmProcess" => "Avaliação de Impacto - CM 001-26" }]
    @attachments = { "success" => true, "results" => [{ "ATTACHMENTCODE" => "code%3D", "NMFILE" => "Anexo I.csv", "NMATTACHMENT" => "Notificação", "FGSAVETOCUR" => 1 }] }
    @main = <<~HTML
      <script>function bye() { window.location = '/softexpert/login?page=home'; }</script><input type="password" name="countersign">
      <a href="#form_#{FORM}"><span>Formulário Controle de Mudanças</span></a><a href="#form_#{IMPACT}">Avaliação de impacto</a>
      <form target="frame_form_#{FORM}" action="form_application.php"><input type="hidden" name="ZOOM" value="#{TOKEN}1"></form>
      <form target="frame_form_#{IMPACT}" action="form_application.php"><input type="hidden" name="ZOOM" value="#{TOKEN}2"></form>
      <iframe src="task_attachment.php?idprocess=x%253D&amp;view=1"></iframe>#{' ' * 5000}
    HTML
    documents = DC010::Documents.new(origin: -> { ORIGIN }, cookies: ->(*) { "session=fake" }, log: ->(message) { @logs << message })
    test = self
    documents.define_singleton_method(:fetch) { |url, **options| test.serve(url, options) }
    documents.instance_variable_set(:@workflows, DC010::WorkflowReader.new(fetch: documents.method(:fetch), log: ->(message) { @logs << message }))
    @engine = DC010::Engine.new(origin: -> { ORIGIN }, cookies: ->(*) { "session=fake" }, documents: documents, asset_prefix: -> { "/se/v90042/" },
      transport: ->(uri, headers, body) { search(uri, body) })
  end

  def search(_uri, body)
    filter = body[:filters].first
    rows = filter.nil? ? @rows.first(1) : { "idProcess" => @rows, "nmProcess" => @related + @rows }.fetch(filter[:field])
    [200, { "content-type" => "application/json" }, JSON.generate(rows)]
  end

  def response(body, type = "text/html; charset=ISO-8859-1")
    Net::HTTPOK.new("1.1", "200", "OK").tap do |res|
      res["content-type"] = type
      res.body = type.include?("ISO") ? body.encode("Windows-1252").b : body.b
      res.instance_variable_set(:@read, true)
    end
  end

  def serve(url, options)
    uri = URI(url)
    @calls << [uri, options]
    case uri.path
    when "/se/v90042/workflow/wf_gen_instance/wf_gen_instance_data.php" then response("<html></html>")
    when "/se/v90042/workflow/wf_task/task_open_activity.php" then response(@main)
    when "/se/v90042/form/efms_exec_html/form_application.php"
      return response("<label>Impacto na rotina?</label><select><option>Sim</option><option selected>Não</option></select>") if options[:form]["ZOOM"].end_with?("2")
      response(<<~HTML)
        <head><title>x</title></head><style>.a{}</style><script>var segredo = "<b>script</b>";</script>
        <table><tr><td><label>Nº CM Único:</label></td><td><input type="text" value="12.046 &amp; 1" disabled></td></tr></table>
        <input type="hidden" value="oculto"><input type="checkbox" checked> Definitiva <input type="checkbox"> Temporária
        <textarea>Atualização &lt;p&gt;da farmacopeia&lt;/p&gt;</textarea>
        <div id="filename"><a href="javascript:viewEletronicFile('#{BLOB}')">AR-01_00.pdf</a></div>
        <iframe src="#{GRID}"></iframe><iframe src="about:blank"></iframe>
        <script>frame.src = "efms_grid.php?oidstructform=9&fgread=1";</script>
      HTML
    when "/se/v90042/form/efms_exec_html/efms_grid.php"
      return response("<table></table>") if uri.query.include?("oidstructform=9")
      response("<table><tr><th>Área</th><th>Parecer</th></tr><tr><td><div>DNP</div></td><td></td><td>Sem impacto <a href=\"javascript:viewEletronicFile('#{GRID_BLOB}')\">laudo.txt</a></td></tr></table>")
    when "/se/v90042/workflow/wf_task/task_attachment.php" then response("<script>var view = 1; var url = \"..\\/..\\/generic\\/gn_attachment\\/attachment_list.php?cdprod=p%253D\\u0026action=2\"; var action = url+\"&fgtype=4&view=\"+view;</script>")
    when "/se/v90042/generic/gn_attachment/attachment_list.php"
      options[:trace] << url << "#{ORIGIN}/se/v90042/ui/reactor/dist/reactor.php?class=um&cdassoc=z%253D&cdprodtypeatt=15&cdprod=p%253D&view=1&class=dois"
      response("<html></html>")
    when "/se/generic/rest/genAttachmentGrid.php" then response(JSON.generate(@attachments), "application/json")
    when "/se/generic/gn_attachment/2.0/downloadAttach.php"
      response(JSON.generate("success" => true, "url" => ["#{ORIGIN}/se/v90042/temp/ODc=\\Anexo%20I.csv"]))
    when "/se/v90042/form/efms_exec_html/efms_gnfile_view_file.php" then response(@file_target || "../../temp/SE_Form/1.txt")
    when "/se/v90042/temp/ODc=/Anexo%20I.csv" then response("código;nome\n1;Método", "text/csv")
    when "/se/v90042/temp/SE_Form/1.txt" then response("Conteúdo do laudo", "text/plain")
    else raise "requisição inesperada: #{uri.path}"
    end
  end

  def read = @engine.call("ler_formulario_workflow", "identificador" => "cm 001-26")

  def test_reads_every_form_with_values_tables_and_attachments
    result = read
    assert result[:ok], result.inspect
    data = result[:data]
    assert_empty data[:problemas]
    assert_equal ["Formulário Controle de Mudanças", "Avaliação de impacto"], data[:formularios]
    text = data[:texto]
    assert_includes text, "Nº CM Único: | 12.046 & 1"
    assert_includes text, "[x] Definitiva [ ] Temporária"
    assert_includes text, "Atualização da farmacopeia"
    assert_includes text, "[Anexo do formulário: AR-01_00.pdf]"
    assert_includes text, "Área | Parecer\nDNP | | Sem impacto [Anexo do formulário: laudo.txt]"
    assert_includes text, "[Tabela sem registros]"
    assert_includes text, "Impacto na rotina? Não"
    refute_match(/segredo|oculto|Sim/, text)
    assert_equal ["AR-01_00.pdf", "laudo.txt", "Anexo I.csv"], data[:anexos].map { |file| file[:nome] }
    assert_equal ["IMPACTO 002-26"], data[:relacionados].map { |item| item[:identificador] }
    refute_includes JSON.generate(result), BLOB
    refute_includes JSON.generate(result), "code%3D"
  end

  def test_only_uses_the_view_mode_and_never_an_action_page
    read
    main = @calls.find { |uri, _| uri.path.end_with?("task_open_activity.php") }.first
    assert_equal "1", URI.decode_www_form(main.query).to_h["typeScreen"]
    assert_equal "1", @calls.first[1][:form]["typeScreen"]
    refute @calls.any? { |uri, _| uri.path.match?(/_action|_rpc|save|delete/) }
    assert @calls.all? { |uri, options| uri.host == "suite.test" && options[:page] }
    filters = @calls.find { |uri, _| uri.path.end_with?("genAttachmentGrid.php") }[1][:json].to_h { |item| [item[:field], item[:filter].first[:value]] }
    assert_equal ["dois", "z%3D", 15], filters.values_at("class", "cdassoc", "cdprodtypeatt")
  end

  def test_reads_attachments_from_the_form_and_from_the_attachment_tab
    files = read[:data][:anexos].to_h { |file| [file[:nome], file[:anexo_ref]] }
    tab = @engine.call("ler_anexo_workflow", "anexo_ref" => files["Anexo I.csv"], "busca" => "METODO")
    assert tab[:ok], tab.inspect
    assert_equal 1, tab[:data][:ocorrencias]
    assert_includes tab[:data][:texto], "1;Método"
    form = @engine.call("ler_anexo_workflow", "anexo_ref" => files["laudo.txt"])
    assert form[:ok], form.inspect
    assert_equal "Conteúdo do laudo", form[:data][:texto]
    assert_equal "CM 001-26", form[:data][:workflow]
    assert_equal "INVALID_REFERENCE", @engine.call("ler_arquivo", "document_ref" => files["laudo.txt"]).dig(:error, :code)
  end

  def test_refuses_attachment_addresses_outside_the_temporary_folder
    ref = read[:data][:anexos].first[:anexo_ref]
    ["https://other.test/se/temp/a.pdf", "../../temp/../form/x.php", "/se/v90042/form/x.php", "-1", ""].each do |target|
      @file_target = target.empty? ? " " : target
      @calls.clear
      refute @engine.call("ler_anexo_workflow", "anexo_ref" => ref)[:ok], target
      assert_equal 1, @calls.size
    end
  end

  def test_ambiguous_identifier_returns_candidates_without_opening_anything
    @rows << @rows.first.merge("idObject" => "2", "idProcess" => "SUPORTE 001-26")
    result = @engine.call("ler_formulario_workflow", "identificador" => "001-26")
    assert_equal ["CM 001-26", "SUPORTE 001-26"], result[:data][:candidatos].map { |item| item[:identificador] }
    assert_empty @calls
    @rows.shift
    assert_equal "SUPORTE 001-26", @engine.call("ler_formulario_workflow", "identificador" => "001-26")[:data][:workflow][:identificador]
  end

  def test_missing_attachment_tab_keeps_the_forms_and_reports_the_problem
    @main = @main.sub("task_attachment.php", "outra.php")
    data = read[:data]
    assert_equal 2, data[:formularios].size
    assert_match(/aba Anexo/, data[:problemas].join)
  end

  def test_token_can_come_from_the_page_script
    @main = @main.gsub(/<form.*?<\/form>/m, "") + "<script>function load_iframe_frame_form_#{FORM}() { Param.push({name:'ZOOM', value: '#{TOKEN}\\/1'}); } function load_iframe_frame_form_#{IMPACT}() { Param.push({name:'ZOOM', value: '#{TOKEN}2'}); }</script>"
    assert_equal ["Formulário Controle de Mudanças", "Avaliação de impacto"], read[:data][:formularios]
  end

  def test_list_fields_show_the_chosen_option
    ids = %w[a b c].map { |letter| letter * 32 }
    option = "d" * 32
    html = ids.map { |id| "<span>Campo</span><select id='oidzoom_#{id}'></select><div id=\"oidzoom_#{id}_loading\" class=\"x\">Processando...</div>" }.join("<br>") +
      "<script>comboList[0] = new comboRelation('1','#{ids[0]}','nmunidade','cm1','2', 'x'); comboList[0].optionselected = '#{option}';" \
      "comboList[1] = new comboRelation('1','#{ids[1]}','nmunidade','cm1','2', 'x'); comboList[1].optionselected = '#{"e" * 32}';" \
      "comboList[2] = new comboRelation('1','#{ids[2]}','nmunidade','cm1','2', 'x');</script>"
    calls = 0
    fetch = lambda do |url, **|
      calls += 1
      assert_includes url, "colentity=nmunidade&nmentity=cm1"
      response(%(["#{ids[0]}",[{"oid":"#{"f" * 32}","fgenabled":1,"value":"Filial"},{"oid":"#{option}","fgenabled":1,"value":"Matriz \\u0026 \\"GO\\""}]]))
    end
    reader = DC010::WorkflowReader.new(fetch: fetch, log: ->(*) {})
    reader.instance_variable_set(:@base, "#{ORIGIN}/se/v90042/")
    reader.instance_variable_set(:@cookies, ->(*) { "" })
    reader.instance_variable_set(:@step, 0)
    reader.instance_variable_set(:@notes, [])
    text = reader.send(:form_text, html, "Teste")
    assert_match(/Matriz & "GO"/, text)
    assert_match(/texto não disponível/, text)
    refute_match(/Processando/, text)
    assert_equal 1, calls
  end

  # ------------------------------------------------------------------ planilhas

  def zip(files)
    central, body = +"".b, +"".b
    files.each do |name, text|
      data, raw, crc = Zlib::Deflate.new(9, -Zlib::MAX_WBITS).deflate(text.b, Zlib::FINISH), text.b, Zlib.crc32(text.b)
      central << [0x02014b50, 20, 20, 0x800, 8, 0, 0, crc, data.bytesize, raw.bytesize, name.bytesize, 0, 0, 0, 0, 0, body.bytesize].pack("VvvvvvvVVVvvvvvVV") << name.b
      body << [0x04034b50, 20, 0x800, 8, 0, 0, crc, data.bytesize, raw.bytesize, name.bytesize, 0].pack("VvvvvvVVVvv") << name.b << data
    end
    body + central + [0x06054b50, 0, 0, files.size, files.size, central.bytesize, body.bytesize, 0].pack("VvvvvVVv")
  end

  def workbook(rows)
    { "xl/workbook.xml" => '<workbook xmlns:r="r"><sheets><sheet name="Lista &amp; Mestra" sheetId="1" r:id="rId7"/></sheets></workbook>',
      "xl/_rels/workbook.xml.rels" => '<Relationships><Relationship Id="rId7" Target="worksheets/sheet3.xml"/></Relationships>',
      "xl/styles.xml" => '<styleSheet><numFmts count="1"><numFmt numFmtId="164" formatCode="dd/mm/yyyy;@"/></numFmts><cellXfs count="3"><xf numFmtId="0"/><xf numFmtId="164"/><xf numFmtId="14"/></cellXfs></styleSheet>',
      "xl/sharedStrings.xml" => '<sst><si><t>Código</t></si><si><r><t>Análise de </t></r><r><t>Riscos</t></r></si><si><t>Vencimento</t></si></sst>',
      "xl/worksheets/sheet3.xml" => "<worksheet><cols><col min=\"1\"/></cols><sheetData>#{rows}</sheetData></worksheet>" }
  end

  def extract(files, **options)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "lista.xlsx")
      File.binwrite(path, zip(files))
      DocumentText.extract(path, **options)
    end
  end

  HEADER = '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c r="C1" t="s"><v>2</v></c></row>'

  def test_spreadsheet_shows_dates_sheet_names_and_skips_formatted_empty_cells
    text = extract(workbook(HEADER + '<row r="2"><c r="A2" t="inlineStr"><is><t>AR-01&#10;GO</t></is></c><c r="B2" s="1"/><c r="C2" s="1"><v>46734</v></c><c r="D2" s="2"><f>A1</f><v>46734.5</v></c><c r="E2"><v>46734</v></c></row><row r="3"><c r="A3" s="1"/></row>'))
    assert_equal "[Planilha: Lista & Mestra]\nA1: Código\tB1: Análise de Riscos\tC1: Vencimento\nA2: AR-01 GO\tC2: 2027-12-13\tD2: 2027-12-13 12:00:00\tE2: 46734\n", text
  end

  # Mesma situação da lista mestra: muitas células vazias formatadas e texto acima do limite.
  def test_large_master_list_is_fast_truncated_with_notice_and_fully_searchable
    empty = (1..40).map { |i| "<c r=\"X#{i}\" s=\"1\"/>" }.join
    rows = (2..15_000).map { |i| "<row r=\"#{i}\"><c r=\"A#{i}\" t=\"str\"><v>AR-#{format('%06d', i)}-GO</v></c><c r=\"B#{i}\" t=\"str\"><v>#{'descrição ' * 20}</v></c><c r=\"C#{i}\" s=\"1\"><v>46734</v></c>#{empty}</row>" }.join
    files = workbook(HEADER + rows)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    text = extract(files)
    assert_operator text.size, :<=, DocumentText::LIMIT
    assert_includes text, "Planilha maior que o limite"
    found, count = DocumentText.search(extract(files, limit: 20_000_000), "ar-014999-go")
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 30
    assert_equal 1, count
    assert_includes found, "[Planilha: Lista & Mestra]\nTítulos prováveis: A1: Código"
    assert_includes found, "C14999: 2027-12-13"
  end
end
