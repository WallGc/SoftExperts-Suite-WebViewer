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

  def test_document_without_pdf_text_reports_ocr_required
    objects = ['<< /Type /Catalog /Pages 2 0 R >>', '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R >>', "<< /Length 0 >>\nstream\n\nendstream"]
    pdf = "%PDF-1.4\n".b
    offsets = objects.each_with_index.map { |obj, i| offset = pdf.bytesize; pdf << "#{i + 1} 0 obj\n#{obj}\nendobj\n"; offset }
    start = pdf.bytesize
    pdf << "xref\n0 5\n0000000000 65535 f \n" << offsets.map { |offset| format("%010d 00000 n \n", offset) }.join
    pdf << "trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n#{start}\n%%EOF\n"
    klass = Class.new(DC010::Documents) { define_method(:fetch) { |*, **| Net::HTTPOK.new('1.1', '200', 'OK').tap { |r| r['content-type'] = 'application/pdf'; r.body = pdf; r.instance_variable_set(:@read, true) } } }
    docs = klass.new(origin: -> { ORIGIN }, cookies: @cookies)
    record = RECORD.merge("view_prefix" => "#{ORIGIN}#{VIEW}", "search_url" => "#{ORIGIN}/machete/defaultframe/73/1100350/search")
    error = assert_raises(DC010::Failure) { docs.read(record, {}) }
    assert_equal "OCR_REQUIRED", error.code
    assert_equal "active", error.state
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
      payload = JSON.generate("fileurl" => "/read.pdf")
      socket.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: #{payload.bytesize}\r\nConnection: close\r\n\r\n#{payload}")
      socket.close
    end
    docs = DC010::Documents.new(origin: -> { origin }, cookies: ->(*) { "session=private" })
    result = docs.send(:fetch, "#{origin}/se/document/dc_document/document_rpc.php", form: { "getHTML5File" => "1", "full_path" => "private path +" })
    assert_equal "/read.pdf", JSON.parse(result.body)["fileurl"]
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
