require "minitest/autorun"
require_relative "../lib/dc010_documents"

class DC010ReaderTest < Minitest::Test
  ORIGIN = "https://suite.test"
  VIEW = "/se/v90042/generic/gn_eletronicfile_view/1.1/view_eletronic_file.php"
  RECORD = { "cdDocument" => 12, "cdRevision" => 34, "nmFile" => "documento.doc" }.freeze

  def setup
    @calls, @logs = [], []
    @params = { "resource" => "document", "cdisosystem" => "73", "permission" => 2, "action" => "4", "cddocument" => "12", "cdrevision" => "34" }
    @initial = "#{ORIGIN}#{VIEW}?#{URI.encode_www_form(@params)}"
    @cookies = ->(url) { assert_equal "suite.test", URI(url).host; "session=private" }
    @config = @params.merge("cdcomplexfilecont" => "56", "selectFile" => 1)
    @tree = [file_node("7", "anexo.pdf", "pdf"), file_node("8", "documento.doc", "doc"), file_node("9", "auxiliar.ini", "ini")]
    @handler = ->(*) { raise "requisição inesperada" }
    fetch = ->(url, **options) { @calls << [URI(url), options]; @handler.call(URI(url), options) }
    @reader = DC010::Reader.new(fetch: fetch, log: ->(message) { @logs << message })
  end

  def file_node(id, name, ext)
    { "object" => { "cdfile" => id, "cdcomplexfilecont" => "56", "nmfile" => name, "extension" => ext, "bnsize" => "123" }, "items" => [] }
  end

  def response(body, type = "text/html; charset=UTF-8")
    Net::HTTPOK.new("1.1", "200", "OK").tap do |res|
      res["content-type"] = type
      res.body = body
      res.instance_variable_set(:@read, true)
    end
  end

  def chooser
    response("<script>ReactLoader.load('document/ElectronicFilePage', document.getElementById('electronicFilePage'), #{JSON.generate(@config)});</script>")
  end

  def selection_flow(uri, options)
    assert_equal "session=private", options[:cookie]
    params = URI.decode_www_form(uri.query.to_s).to_h
    if uri.path.end_with?("simple_electronic_file_tree.php")
      assert_equal "4", params["action"]
      assert_equal "2", params["permission"]
      response(JSON.generate(@tree), "application/json")
    elsif params["cdfile"]
      response("selected-#{params['cdfile']}", "application/msword")
    elsif params["selectFile"]
      chooser
    else
      target = "#{VIEW}?#{URI.encode_www_form(@params.merge('selectFile' => 1, 'timeout' => 1))}"
      response("<script>function loadDoc() { openWindow('#{CGI.escapeHTML(target)}', 1200, 500); }</script>")
    end
  end

  def test_lists_all_files_without_downloading_or_converting_them
    @handler = method(:selection_flow)
    result = @reader.resolve(@initial, RECORD, cookies: @cookies, listing: true)
    assert_equal %w[anexo.pdf documento.doc], result[:files].map { |file| file[:name] }
    assert_equal [".pdf", ".doc"], result[:files].map { |file| file[:ext] }
    assert_equal 3, @calls.size
    refute @calls.any? { |uri, _| URI.decode_www_form(uri.query.to_s).to_h.key?("cdfile") }
  end

  def test_reads_the_selected_attachment_and_preserves_document_revision_and_read_permissions
    @handler = method(:selection_flow)
    result = @reader.resolve(@initial, RECORD, cookies: @cookies, index: 1)
    assert_equal "selected-8", result[:response].body
    assert_equal "documento.doc", result[:record]["nmFile"]
    assert_equal 0, result[:index]
    params = URI.decode_www_form(@calls.last[0].query).to_h
    assert_equal @params.transform_values(&:to_s), params.slice(*@params.keys)
    assert_equal "8", params["cdfile"]
    refute @logs.join.include?("private")
    refute @logs.join.include?("cddocument=")
  end

  def test_bad_attachment_index_does_not_download_any_file
    @handler = method(:selection_flow)
    failure = assert_raises(DC010::Failure) { @reader.resolve(@initial, RECORD, cookies: @cookies, index: 99) }
    assert_equal "INVALID_ARGUMENT", failure.code
    assert_equal 3, @calls.size
  end

  def test_follows_the_pdf_form_and_html5_service_without_changing_permissions
    fields = @params.slice("cddocument", "cdrevision", "action").merge("cdfile" => "7", "full_path" => "private-path", "watermark" => "on")
    input = fields.map { |key, value| "<input type='hidden' name='#{key}' value='#{value}'>" }.join
    @handler = lambda do |uri, options|
      case uri.path
      when VIEW
        response("<form id='fmopen'>#{input}</form><script>urlForm = '../../../document/webviewer/webviewer.php'; document.getElementById('fmopen').submit();</script>")
      when "/se/v90042/document/webviewer/webviewer.php"
        assert_equal fields, options[:form]
        response(<<~HTML)
          <script>$.ajax({ method: "POST", data: {
            getHTML5File: 1,
            full_path: 'private-path', cdfile: 7, converted: '', nosession: '',
            cdrevision: 34, cddocument: 12, save_permission: '0', print_permission: '0', fglanguage: '0'
          }});</script>
        HTML
      when "/se/v90042/document/dc_document/document_rpc.php"
        assert_equal "1", options[:form]["getHTML5File"]
        assert_equal "0", options[:form]["save_permission"]
        assert_equal "0", options[:form]["print_permission"]
        response(JSON.generate("fileurl" => "#{ORIGIN}/se/temp/read.pdf?key=private-key"), "application/json")
      when "/se/temp/read.pdf"
        assert_nil options[:form]
        response("%PDF-authorized", "application/pdf")
      else
        raise "requisição inesperada"
      end
    end
    result = @reader.resolve(@initial, RECORD, cookies: @cookies)
    assert_equal "%PDF-authorized", result[:response].body
    refute @logs.join.include?("private-path")
    refute @logs.join.include?("private-key")
  end

  def test_print_package_identifies_the_app_and_returns_the_launcher
    link = "sesuite-file-net:#{["#{ORIGIN}/se/v90042/temp/a1.jnlp"].pack("m0")}"
    @handler = ->(*) { response("<script>window.location.href = '#{link}';</script>") }
    assert_equal "#{ORIGIN}/se/v90042/temp/a1.jnlp", @reader.print_package(@initial, RECORD, cookies: @cookies)
    uri, options = @calls.last
    assert_equal ["/se/v90042/document/dc_view_document/docvariable_eletronic_file.php", "cddocument=12&print_document=1"], [uri.path, uri.query]
    assert_match(/Windows NT/, options[:agent])
  end

  def test_rejects_foreign_popups_before_requesting_them
    @handler = ->(*) { response("<script>window.open('https://other.test/read');</script>") }
    error = assert_raises(DC010::Failure) { @reader.resolve(@initial, RECORD, cookies: @cookies) }
    assert_equal "INVALID_SERVER", error.code
    assert_equal 1, @calls.size
  end

  def test_rejects_edit_actions_and_changed_document_or_revision
    [{ "action" => "2" }, { "permission" => 1 }, { "cddocument" => "99" }, { "cdrevision" => "99" }].each do |change|
      @config = @params.merge("cdcomplexfilecont" => "56").merge(change)
      @handler = ->(*) { chooser }
      assert_raises(DC010::Failure) { @reader.resolve(@initial, RECORD, cookies: @cookies) }
    end
  end

  def test_rejects_loops_without_waiting_for_a_timeout
    @handler = ->(*) { response("<script>window.open('#{@initial}');</script>") }
    assert_raises(DC010::Failure) { @reader.resolve(@initial, RECORD, cookies: @cookies) }
    assert_equal 1, @calls.size
  end

  def test_documents_list_metadata_and_read_only_the_chosen_file
    @tree = [file_node("7", "anexo.txt", "txt"), file_node("8", "principal.txt", "txt")]
    @handler = lambda do |uri, options|
      result = selection_flow(uri, options)
      uri.query.to_s.include?("cdfile=") ? response(result.body, "text/plain") : result
    end
    handler = ->(url, **options) { @calls << [URI(url), options]; @handler.call(URI(url), options) }
    klass = Class.new(DC010::Documents) { define_method(:fetch) { |url, **options| handler.call(url, **options) } }
    docs = klass.new(origin: -> { ORIGIN }, cookies: @cookies)
    record = RECORD.merge("view_prefix" => "#{ORIGIN}#{VIEW}", "search_url" => "#{ORIGIN}/machete/defaultframe/73/1100350/search")
    listing = docs.list(record)
    assert_equal ["anexo.txt", "principal.txt"], listing[:arquivos].map { |file| file[:nome] }
    assert_equal [0, 1], listing[:arquivos].map { |file| file[:arquivo] }
    assert_equal 3, @calls.size
    data = docs.read(record, { "arquivo" => 1 })
    assert_equal "selected-8", data[:texto]
    assert_equal "principal.txt", data[:nome]
    assert_equal 1, @calls.count { |uri, _| uri.query.to_s.include?("cdfile=") }
  end

  # Documento fictício com vários anexos no seletor; bodies: id => [corpo, tipo].
  def selector_documents(bodies, **options)
    @handler = lambda do |uri, request|
      id = URI.decode_www_form(uri.query.to_s).to_h["cdfile"]
      id ? response(*bodies.fetch(id)) : selection_flow(uri, request)
    end
    handler = ->(url, **request) { @calls << [URI(url), request]; @handler.call(URI(url), request) }
    klass = Class.new(DC010::Documents) { define_method(:fetch) { |url, **request| handler.call(url, **request) } }
    klass.new(origin: -> { ORIGIN }, cookies: @cookies, **options)
  end

  def full_record
    RECORD.merge("idDocument" => "POP TESTE 0002", "view_prefix" => "#{ORIGIN}#{VIEW}", "search_url" => "#{ORIGIN}/machete/defaultframe/73/1100350/search")
  end

  def test_without_a_file_every_attachment_is_delivered_for_the_ai_to_decide
    @tree = [file_node("7", "calculos.txt", "txt"), file_node("8", "quebrado.pdf", "pdf"), file_node("9", "POP TESTE 0002.txt", "txt")]
    docs = selector_documents({ "7" => ["planilha", "text/plain"], "8" => ["%PDF-invalido", "application/pdf"], "9" => ["procedimento", "text/plain"] })
    data = docs.read(full_record, {})
    assert_equal ["calculos.txt", "quebrado.pdf", "POP TESTE 0002.txt"], data[:conteudos].map { |item| item[:nome] }
    assert_equal ["planilha", nil, "procedimento"], data[:conteudos].map { |item| item[:texto] }
    assert_equal "TEXT_UNAVAILABLE", data[:conteudos][1][:erro][:code]
    assert_equal 3, data[:arquivos].size
    assert_nil data[:continuar]
  end

  def test_all_attachments_can_be_read_in_parts_without_losing_text
    @tree = [file_node("7", "a.txt", "txt"), file_node("8", "b.txt", "txt")]
    docs = selector_documents({ "7" => ["abcdefg", "text/plain"], "8" => ["12345", "text/plain"] })
    texts, arguments = Hash.new { |hash, key| hash[key] = +"" }, {}
    10.times do
      data = docs.read(full_record, arguments.merge("limite" => 3))
      assert_operator data[:conteudos].sum { |item| item[:texto].size }, :<=, 3
      data[:conteudos].each { |item| texts[item[:nome]] << item[:texto] }
      break unless data[:continuar]
      arguments = data[:continuar].transform_keys(&:to_s)
    end
    assert_equal({ "a.txt" => "abcdefg", "b.txt" => "12345" }, texts)
  end

  def test_expired_session_is_not_hidden_as_an_attachment_error
    docs = selector_documents({ "7" => ["texto", "text/plain"] })
    inner = @handler
    @handler = lambda do |uri, request|
      raise DC010::Failure.new("SESSION_EXPIRED", "expirou", state: "expired") if uri.query.to_s.include?("cdfile=8")
      inner.call(uri, request)
    end
    @tree = [file_node("7", "a.txt", "txt"), file_node("8", "b.txt", "txt")]
    assert_equal "SESSION_EXPIRED", assert_raises(DC010::Failure) { docs.read(full_record, {}) }.code
  end

  def pdf(objects)
    data = "%PDF-1.4\n".b
    offsets = objects.each_with_index.map { |obj, i| offset = data.bytesize; data << "#{i + 1} 0 obj\n".b << obj.b << "\nendobj\n".b; offset }
    start = data.bytesize
    data << "xref\n0 #{objects.size + 1}\n0000000000 65535 f \n" << offsets.map { |offset| format("%010d 00000 n \n", offset) }.join
    data << "trailer\n<< /Size #{objects.size + 1} /Root 1 0 R >>\nstartxref\n#{start}\n%%EOF\n"
  end

  def blank_pdf(count)
    kids = (0...count).map { |i| "#{i + 3} 0 R" }.join(" ")
    pdf(['<< /Type /Catalog /Pages 2 0 R >>', "<< /Type /Pages /Kids [#{kids}] /Count #{count} >>"] +
      ['<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << >> >>'] * count)
  end

  def test_document_without_pdf_text_reports_ocr_required
    @tree = [file_node("7", "scan.pdf", "pdf")]
    [->(_, pages, **) { pages.to_h { |n| [n, ""] } }, ->(*, **) { raise PdfOcr::Unavailable, "sem idioma" }].each do |ocr|
      docs = selector_documents({ "7" => [blank_pdf(1), "application/pdf"] }, ocr: ocr)
      error = assert_raises(DC010::Failure) { docs.read(full_record, { "arquivo" => 0 }) }
      assert_equal "OCR_REQUIRED", error.code
      assert_equal "active", error.state
    end
  end

  def test_long_scans_continue_from_where_the_ocr_stopped
    @tree = [file_node("7", "scan.pdf", "pdf"), file_node("8", "b.txt", "txt")]
    asked = []
    ocr = ->(_, pages, **) { asked << pages; pages.first(1).to_h { |n| [n, "texto #{n}"] } }
    docs = selector_documents({ "7" => [blank_pdf(3), "application/pdf"], "8" => ["fim", "text/plain"] }, ocr: ocr)
    text, arguments, last = +"", {}, nil
    6.times do
      last = docs.read(full_record, arguments)
      assert_equal true, last[:conteudos][0][:ocr]
      text << last[:conteudos][0][:texto]
      break unless last[:continuar]
      arguments = last[:continuar].transform_keys(&:to_s)
    end
    assert_equal [[1, 2, 3], [2, 3], [3]], asked
    assert_equal ["texto 1", "texto 2", "texto 3"], text.scan(/texto \d/)
    assert_equal "fim", last[:conteudos][1][:texto]
    assert_includes last[:aviso], "OCR"
  end

  def test_ocr_layout_keeps_table_values_beside_their_parameter
    words = [["Temperatura", 10, 100, 110, 20], ["Pressão", 10, 150, 70, 20], ["185", 400, 103, 30, 18], ["°C", 438, 102, 20, 18], ["2,5", 400, 151, 30, 20]]
    assert_equal "Temperatura\t185 °C\nPressão\t2,5", PdfOcr.layout(words)
  end

  def test_windows_ocr_runs_locally_on_a_rendered_page
    content = "BT /F1 28 Tf 72 700 Td (Temperatura maxima 185) Tj ET"
    file = pdf(['<< /Type /Catalog /Pages 2 0 R >>', '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
      "<< /Length #{content.bytesize} >>\nstream\n#{content}\nendstream", '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'])
    Dir.mktmpdir("ocr acentuação ") do |dir|
      path = File.join(dir, "página.pdf")
      File.binwrite(path, file)
      text = begin
        PdfOcr.recognize(path, [1])[1]
      rescue PdfOcr::Unavailable => error
        skip error.message # Windows sem idioma de OCR instalado
      end
      assert_match(/Temperatura.*185/, text)
    end
  end

  def test_http_pdf_service_posts_form_and_preserves_cookies
    server = TCPServer.new("127.0.0.1", 0)
    origin = "http://127.0.0.1:#{server.addr[1]}"
    captured = Queue.new
    thread = Thread.new do
      socket = server.accept
      first = socket.gets
      headers = {}
      while (line = socket.gets) && line != "\r\n"
        key, value = line.split(":", 2)
        headers[key.downcase] = value.strip
      end
      body = socket.read(headers.fetch("content-length", "0").to_i)
      captured << [first, headers, body]
      payload = "<script>window.location.href = 'sesuite-file-net:abc'</script>" + JSON.generate("fileurl" => "/read.pdf")
      socket.write("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: #{payload.bytesize}\r\nConnection: close\r\n\r\n#{payload}")
      socket.close
    end
    docs = DC010::Documents.new(origin: -> { origin }, cookies: ->(*) { "session=private" })
    result = docs.send(:fetch, "#{origin}/se/document/dc_document/document_rpc.php", form: { "getHTML5File" => "1", "full_path" => "private path +" })
    assert_equal "/read.pdf", JSON.parse(result.body[/\{.*/])["fileurl"]
    line, headers, body = captured.pop(timeout: 2)
    assert line.start_with?("POST ")
    assert_equal "session=private", headers["cookie"]
    assert_equal({ "getHTML5File" => "1", "full_path" => "private path +" }, URI.decode_www_form(body).to_h)
  ensure
    server&.close
    thread&.join(1)
    thread&.kill
  end
end
