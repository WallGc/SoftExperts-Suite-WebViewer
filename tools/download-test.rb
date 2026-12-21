require "minitest/autorun"
require "tmpdir"
require "zlib"
require "base64"
require_relative "../lib/dc010_documents"

# Download pedido pela IA: original, PDF, pacote da impressão, bloqueios e destino.
class DownloadTest < Minitest::Test
  ORIGIN = "https://suite.test"
  VIEW = "/se/v90042/generic/gn_eletronicfile_view/1.1/view_eletronic_file.php"
  PRINT = "/se/v90042/document/dc_view_document/docvariable_eletronic_file.php"
  RECORD = { "cdDocument" => 12, "cdRevision" => 34, "idDocument" => "MA 1", "idRevision" => "004", "nmFile" => "MA 1.docx",
    "view_prefix" => "#{ORIGIN}#{VIEW}", "search_url" => "#{ORIGIN}/machete/defaultframe/87/1100350/search" }.freeze

  def setup
    @dir = Dir.mktmpdir("download-test-")
    @calls, @flags, @revision = [], {}, "004"
    @package = { "MA 1.docx" => "PK original word", "ANEXO.xlsx" => "PK planilha", "MA 1.exp" => %("REVISÃO" "'004") }
    @docs = DC010::Documents.new(origin: -> { ORIGIN }, cookies: ->(*) { "session=fake" }, downloads: -> { File.join(@dir, "SE Suite") })
    test = self
    @docs.define_singleton_method(:fetch) { |url, **options| test.serve(url, options) }
    @docs.instance_variable_set(:@reader, DC010::Reader.new(fetch: @docs.method(:fetch), log: ->(*) {}))
  end

  def teardown = FileUtils.rm_rf(@dir)

  def response(body, type = "text/html; charset=UTF-8")
    Net::HTTPOK.new("1.1", "200", "OK").tap do |res|
      res["content-type"] = type
      res.body = body.b
      res.instance_variable_set(:@read, true)
    end
  end

  def zip(files)
    central, body = +"".b, +"".b
    files.each do |name, text|
      raw = text.b
      crc = Zlib.crc32(raw)
      central << [0x02014b50, 20, 20, 0x800, 0, 0, 0, crc, raw.bytesize, raw.bytesize, name.bytesize, 0, 0, 0, 0, 0, body.bytesize].pack("VvvvvvvVVVvvvvvVV") << name.b
      body << [0x04034b50, 20, 0x800, 0, 0, 0, crc, raw.bytesize, raw.bytesize, name.bytesize, 0].pack("VvvvvvVVVvv") << name.b << raw
    end
    body + central + [0x06054b50, 0, 0, files.size, files.size, central.bytesize, body.bytesize, 0].pack("VvvvvVVv")
  end

  def serve(url, options)
    uri = URI(url)
    @calls << uri
    case uri.path
    when VIEW then @view || response("%PDF-leitura", "application/pdf")
    when PRINT then @print || response("<script>location='#{ORIGIN}/se/v90042/temp/a1.jnlp'</script>")
    when "/se/v90042/temp/a1.jnlp"
      args = { "arquivo" => "#{ORIGIN}/se/v90042/temp/a1.zip" }.merge(@flags)
      response(args.map { |key, value| "<argument>#{Base64.strict_encode64("-#{key}=#{value}")}</argument>" }.join, "application/x-java-jnlp-file")
    when "/se/v90042/temp/a1.zip" then response(zip(@package), "application/zip")
    when "/se/v90042/temp/a1.exp" then raise DC010::Failure.new("FILE_UNAVAILABLE", "sem .exp", state: "active")
    else raise "requisição inesperada: #{uri.path}"
    end
  end

  # Seletor de arquivos do Suite, usado só para a numeração.
  def list(*files)
    listed = files.map { |name, size| { name: name, ext: File.extname(name), size: size } }
    reader = @docs.instance_variable_get(:@reader)
    reader.define_singleton_method(:resolve) { |*, **| { files: listed } }
  end

  def saved(result) = File.binread(result[:salvo_em])
  def code(&) = assert_raises(DC010::Failure, &).code

  def test_word_original_comes_from_the_print_package_without_opening_office
    original = OfficeConvert.method(:convert)
    OfficeConvert.define_singleton_method(:convert) { |*, **| raise "não deve converter" }
    @package.delete("ANEXO.xlsx")
    result = @docs.download(RECORD, {})
    assert_equal "PK original word", saved(result)
    assert_equal "MA 1.docx", result[:nome]
    refute result.key?(:alerta)
    assert_equal "cddocument=12&print_document=1", @calls.find { |uri| uri.path == PRINT }.query
    refute @calls.any? { |uri| uri.path == VIEW }, "o download não usa o atalho de leitura"
  ensure
    OfficeConvert.define_singleton_method(:convert, original)
  end

  def test_pdf_file_is_kept_and_spreadsheet_has_no_pdf
    @package = { "MA 1.pdf" => "%PDF-original" }
    result = @docs.download(RECORD, { "formato" => "pdf" })
    assert_equal ["MA 1.pdf", "%PDF-original"], [result[:nome], saved(result)]
    @package = { "GQ 1.xlsx" => "PK planilha" }
    result = @docs.download(RECORD.merge("nmFile" => "Lista.xlsx"), {})
    assert_equal ["Lista.xlsx", "PK planilha"], [result[:nome], saved(result)]
    assert_equal "FORMAT_UNAVAILABLE", code { @docs.download(RECORD, { "formato" => "pdf" }) }
  end

  def test_file_number_follows_the_list_not_the_package_order
    list(["ANEXO.xlsx", 11], ["MA 1.docx", 16])
    assert_equal "PK planilha", saved(@docs.download(RECORD, { "arquivo" => 0 }))
    assert_equal "PK original word", saved(@docs.download(RECORD, { "arquivo" => 1 }))
    assert_equal "INVALID_ARGUMENT", code { @docs.download(RECORD, { "arquivo" => 2 }) }
    error = assert_raises(DC010::Failure) { @docs.download(RECORD, {}) }
    assert_match(/2 arquivos.*0: ANEXO.xlsx; 1: MA 1.docx/, error.message)
  end

  def test_internal_package_names_are_matched_by_size_and_format
    @package = { "9f-3.pdf" => "%PDF-dois", "9f-1.pdf" => "%PDF-um", "9f-2.docx" => "PK" }
    list(["Anexo 1.pdf", 7], ["Anexo 2.pdf", 9], ["REG.docx", 99])
    result = @docs.download(RECORD, { "arquivo" => 1 })
    assert_equal ["Anexo 2.pdf", "%PDF-dois"], [result[:nome], saved(result)]
    assert_equal "REG.docx", @docs.download(RECORD, { "arquivo" => 2 })[:nome]
    list(["Anexo 1.pdf", 5])
    assert_equal "DOWNLOAD_UNAVAILABLE", code { @docs.download(RECORD, { "arquivo" => 0 }) }
  end

  def test_print_refused_by_the_server_saves_nothing
    @print = response("<html>Sem permissão</html>")
    assert_equal "DOWNLOAD_UNAVAILABLE", code { @docs.download(RECORD, {}) }
    refute Dir.exist?(File.join(@dir, "SE Suite"))
  end

  def test_download_disabled_by_the_suite_is_respected
    @flags = { "disablesave" => "1" }
    assert_equal "DOWNLOAD_BLOCKED", code { @docs.download(RECORD, {}) }
    refute Dir.exist?(File.join(@dir, "SE Suite"))
  end

  def test_different_revision_is_reported_and_ambiguous_package_is_refused
    @package = @package.slice("MA 1.docx").merge("MA 1.exp" => %("REVISÃO" "'005"))
    assert_match(/revisão 005/, @docs.download(RECORD, {})[:alerta])
    @package = { "x.docx" => "PK1", "y.docx" => "PK2" }
    list(["MA 1.docx", 9])
    assert_equal "DOWNLOAD_UNAVAILABLE", code { @docs.download(RECORD, {}) }
  end

  def test_workflow_attachment_is_saved_and_executables_are_refused
    name, body = "Laudo.docx", "PK anexo"
    reader = Object.new
    reader.define_singleton_method(:file_url) { |file, **| ["#{ORIGIN}#{VIEW}", file[:nome]] }
    @docs.instance_variable_set(:@workflows, reader)
    @view = response(body, "application/octet-stream")
    record = { "idProcess" => "CM 1-26", "view_prefix" => "#{ORIGIN}#{VIEW}", "file" => { nome: name, origem: "Aba Anexo" } }
    result = @docs.download_workflow_file(record, {})
    assert_equal [body, "CM 1-26"], [saved(result), result[:workflow]]
    record["file"] = record["file"].merge(nome: "abrir.pdf.exe")
    assert_equal "DOWNLOAD_BLOCKED", code { @docs.download_workflow_file(record, {}) }
  end

  def test_names_stay_inside_the_folder_and_nothing_is_overwritten
    folder = File.join(@dir, "SE Suite")
    first = AiDownload.save("um", "..\\..\\fora/Laudo: 1?.pdf", folder: folder)
    second = AiDownload.save("dois", "Laudo_ 1_.pdf", folder: folder)
    assert_equal ["Laudo_ 1_.pdf", "Laudo_ 1_ (2).pdf"], [first, second].map { |path| File.basename(path) }
    assert_equal "um", File.binread(first)
    assert_equal [folder], [first, second].map { |path| File.dirname(path) }.uniq
    assert_equal "_CON.txt", AiDownload.file_name("CON.txt")
    assert_equal "arquivo", AiDownload.file_name("..")
    assert AiDownload.blocked?("a.pdf.EXE. ")
  end

  def test_engine_requires_exactly_one_reference
    engine = DC010::Engine.allocate
    [{}, { "document_ref" => "a", "anexo_ref" => "b" }, { "document_ref" => "a", "pasta" => "C:/" }].each do |arguments|
      assert_equal "INVALID_ARGUMENT", code { engine.send(:download_file, { headers: {} }, arguments) }
    end
  end
end
