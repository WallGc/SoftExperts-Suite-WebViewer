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

  def test_excel_handles_suite_package_password_and_real_workbook_password_separately
    skip "Excel não instalado" unless OfficeConvert.available?("Excel")
    Dir.mktmpdir("sesuite-xls-password-") do |dir|
      source = File.join(dir, "planilha.xls")
      FileUtils.cp(File.expand_path("fixtures/teste.xls", __dir__), source)
      original = File.binread(source)
      output = OfficeConvert.convert(source, password: "metadata-from-the-suite-package-which-is-not-a-workbook-password")
      assert File.binread(output).start_with?("PK")
      assert_equal original, File.binread(source)
      protected_source = File.join(dir, "protegida.xls")
      script = <<~'PS'
        $ErrorActionPreference = 'Stop'
        $x = New-Object -ComObject Excel.Application
        $x.Visible = $false; $x.DisplayAlerts = $false; $x.AutomationSecurity = 3
        try {
          $wb = $x.Workbooks.Open($env:T_SRC, 0, $true)
          $wb.SaveAs($env:T_DST, 56, 'se-test-123', '')
          $wb.Close($false)
        } finally { $x.Quit() }
      PS
      code = HiddenProcess.start("powershell.exe", "-NoProfile", "-NonInteractive", "-STA", "-EncodedCommand",
        [script.encode("UTF-16LE")].pack("m0"), env: { "T_SRC" => OfficeConvert.win(source), "T_DST" => OfficeConvert.win(protected_source) }, wait: true, timeout: 45)
      assert_equal 0, code
      output = OfficeConvert.convert(protected_source, password: "se-test-123")
      assert File.binread(output).start_with?("PK")
      assert_raises(RuntimeError) { OfficeConvert.convert(protected_source, password: "incorrect") }
    end
  end

  def test_worker_is_reused_and_recovers_after_failures
    skip "Word não instalado" unless OfficeConvert.available?("Word")
    Dir.mktmpdir("office-ação-") do |dir|
      source = File.join(dir, "documento.doc")
      FileUtils.cp(File.expand_path("fixtures/teste.doc", __dir__), source)
      run = ->(name, password = "") { OfficeConvert.convert_file(source, File.join(dir, name), { "NMTITLE" => "Título" }, password, "Word") }
      run.("1.pdf")
      worker = OfficeConvert.worker("Word")
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert File.binread(run.("2.pdf", "sênha")).start_with?("%PDF")
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 3
      error = assert_raises(RuntimeError) { OfficeConvert.convert_file(File.join(dir, "ausente.doc"), File.join(dir, "x.pdf"), {}, nil, "Word") }
      assert_includes error.message, "Word não converteu"
      assert_same worker, OfficeConvert.worker("Word"), "erro no documento não derruba o processo"
      worker.stop
      assert File.binread(run.("3.pdf")).start_with?("%PDF")
      refute_same worker, OfficeConvert.worker("Word")
      folder = worker.instance_variable_get(:@dir)
      100.times { File.exist?(folder) ? sleep(0.1) : break }
      refute File.exist?(folder), "processo encerrado remove a pasta"
    end
  end

  def test_docx_native_pagination_and_pdf_export_preserve_original
    skip "Word não instalado" unless OfficeConvert.available?("Word")
    Dir.mktmpdir("word-layout-") do |dir|
      source = File.join(dir, "documento.docx")
      script = '$w = New-Object -ComObject Word.Application; try { $d = $w.Documents.Open($env:T_SRC, $false, $true); ' \
               '$d.SaveAs([ref]$env:T_DST, [ref]16); $d.Close() } finally { $w.Quit() }'
      env = { "T_SRC" => OfficeConvert.win(File.expand_path("fixtures/teste.doc", __dir__)), "T_DST" => OfficeConvert.win(source) }
      assert system(env, "powershell.exe", "-NoProfile", "-STA", "-Command", script)
      original = File.binread(source)
      pdf = OfficeConvert.convert(source, vars: { "NMTITLE" => "Título atualizado" })
      assert File.binread(pdf).start_with?("%PDF")
      assert_equal original, File.binread(source)
    end
  end
end
