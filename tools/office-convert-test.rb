require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "../lib/office_convert"

class OfficeConvertTest < Minitest::Test
  def test_legacy_office_files_convert_without_changing_originals
    Dir.mktmpdir("office-test-") do |dir|
      { "doc" => ["Word", "%PDF"], "xls" => ["Excel", "PK"] }.each do |ext, (app, signature)|
        next unless OfficeConvert.available?(app)
        source = File.join(dir, "arquivo com espaços.#{ext}")
        original = File.binread(File.join(__dir__, "fixtures/teste.#{ext}"))
        File.binwrite(source, original)
        output = OfficeConvert.convert(source)
        assert File.binread(output).start_with?(signature), "#{app}: saída inválida"
        assert_equal original, File.binread(source)
      end
    end
  end

  def test_word_cache_reuses_identical_content_and_invalidates_for_metadata_or_password
    skip "Word não instalado" unless OfficeConvert.available?("Word")
    OfficeConvert.cleanup_cache
    original_converter = OfficeConvert.method(:convert_file)
    calls = Queue.new
    OfficeConvert.define_singleton_method(:convert_file) do |source, destination, values, password, app|
      calls << app
      sleep 0.05
      File.binwrite(destination, "%PDF-test #{values} #{password}")
      destination
    end
    Dir.mktmpdir do |dir|
      sources = %w[a.doc b.doc].map { |name| File.join(dir, name) }
      sources.each { |source| File.binwrite(source, "same DOC contents") }
      begin
        threads = sources.map { |source| Thread.new { OfficeConvert.convert(source, vars: { "TITLE" => "A" }) } }
        outputs = threads.map(&:value)
        assert_equal 1, calls.size, "mesmo conteúdo simultâneo deve gerar uma só conversão"
        assert_equal File.binread(outputs[0]), File.binread(outputs[1])
        OfficeConvert.convert(sources[0], vars: { "TITLE" => "B" })
        assert_equal 2, calls.size
        OfficeConvert.convert(sources[0], vars: { "TITLE" => "B" }, password: "different")
        assert_equal 3, calls.size
        File.binwrite(sources[1], "changed DOC contents")
        OfficeConvert.convert(sources[1], vars: { "TITLE" => "A" })
        assert_equal 4, calls.size
      ensure
        OfficeConvert.define_singleton_method(:convert_file, original_converter)
        OfficeConvert.cleanup_cache
      end
    end
  end

  def test_hidden_worker_reports_output_errors_and_unicode_environment
    out, err, code = OfficeConvert.run_ps('$env:HC_TEST', { "HC_TEST" => "ação com espaços" })
    assert_equal 0, code
    assert_equal "ação com espaços", out.strip
    assert_empty err
    _, err, code = OfficeConvert.run_ps("throw 'falha de teste'", {})
    assert_equal 1, code
    assert_includes err, "falha de teste"
    out, _, code = OfficeConvert.run_ps('[Diagnostics.Process]::GetCurrentProcess().MainWindowHandle.ToInt64()', {})
    assert_equal 0, code
    assert_equal "0", out.strip
  end

  def test_docx_native_pagination_and_pdf_export_preserve_original
    skip "Word não instalado" unless OfficeConvert.available?("Word")
    Dir.mktmpdir("word-layout-") do |dir|
      source = File.join(dir, "documento.docx")
      variables = File.join(dir, "vars.json")
      File.write(variables, "{}")
      script = OfficeConvert::WORD_PS.sub('$doc.ExportAsFixedFormat($env:HC_DST, 17)', '$destination = $env:HC_DST; $format = 16; $doc.SaveAs2([ref]$destination, [ref]$format)')
      _, err, status = OfficeConvert.run_ps(script, {
        "HC_SRC" => OfficeConvert.win(File.expand_path("fixtures/teste.doc", __dir__)),
        "HC_DST" => OfficeConvert.win(source), "HC_VARS" => OfficeConvert.win(variables)
      })
      assert_equal 0, status, err
      original = File.binread(source)
      pdf = OfficeConvert.convert(source, vars: { "NMTITLE" => "Título atualizado" })
      assert File.binread(pdf).start_with?("%PDF")
      assert_equal original, File.binread(source)
    end
  end
end
