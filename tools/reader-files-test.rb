require "minitest/autorun"
require "tmpdir"
require_relative "../lib/doc_reader"
require_relative "../lib/settings"

class ReaderFilesTest < Minitest::Test
  def zip(files, compressed: true)
    out = "".b
    central = "".b
    files.each do |name, data|
      name = name.encode("UTF-8").b
      data = data.b
      packed = compressed ? Zlib::Deflate.new(6, -15).then { |z| begin z.deflate(data, Zlib::FINISH) ensure z.close end } : data
      method = compressed ? 8 : 0
      crc = Zlib.crc32(data)
      central << [0x02014b50, 20, 20, 0x800, method, 0, 0, crc, packed.bytesize, data.bytesize, name.bytesize, 0, 0, 0, 0, 0, out.bytesize].pack("VvvvvvvVVVvvvvvVV") << name
      out << [0x04034b50, 20, 0x800, method, 0, 0, crc, packed.bytesize, data.bytesize, name.bytesize, 0].pack("VvvvvvVVVvv") << name << packed
    end
    out + central + [0x06054b50, 0, 0, files.size, files.size, central.bytesize, out.bytesize, 0].pack("VvvvvVVv")
  end

  def test_all_package_files_are_available_as_unmodified_individual_files
    Dir.mktmpdir do |dir|
      files = { "relatório.txt" => "primeiro conteúdo", "pasta/dados.csv" => "A;B\n1;2", "../../fora.txt" => "sem escapar", "relatório.exp" => '"NMTITLE" "Título"', "relatório.ini" => "top-margin: 20", "META.INI" => "[files]" }
      source = File.join(dir, "pacote.zip")
      File.binwrite(source, zip(files))
      session = DocReader.prepare_package(source, name: "pacote.zip", log: ->(*) {})
      begin
        assert_equal 3, session[:files].size
        assert_equal "Título", session[:files][0][:vars]["NMTITLE"]
        session[:files].each_with_index do |item, index|
          assert_equal files[item[:name]].b, File.binread(File.join(session[:dir], item[:file]))
          assert_equal File.expand_path(session[:dir]), File.dirname(File.expand_path(File.join(session[:dir], item[:file])))
          session[:selected] = index
          assert_equal item, DocReader.selected_file(session)
        end
        info = JSON.parse(File.read(File.join(session[:dir], "info.json")))
        assert_equal session[:files].map { |item| item[:name] }, info["files"].map { |item| item["name"] }
      ensure
        DocReader.cleanup(session, log: ->(*) {}).join
      end
    end
  end

  def test_doc_preview_is_converted_but_download_source_remains_the_original
    Dir.mktmpdir do |dir|
      session = { id: "test", dir: dir, title: "DOC", selected: 0 }
      original = File.binread(File.join(__dir__, "fixtures/teste.doc"))
      converter = OfficeConvert.method(:convert)
      calls = []
      OfficeConvert.define_singleton_method(:convert) do |source, **options|
        calls << [source, options]
        destination = source.sub(/\.doc$/, "-convertido.pdf")
        File.binwrite(destination, "%PDF-test-preview")
        destination
      end
      begin
        DocReader.populate(session, original, name: "arquivo.doc", ext: ".doc", log: ->(*) {})
        item = session[:files].first
        assert_equal 1, calls.size
        assert_equal ".doc", item[:ext]
        assert_equal ".pdf", item[:render_ext]
        refute item[:pending]
        refute item[:open_direct]
        refute_equal item[:render_file], item[:file]
        assert_equal original, File.binread(File.join(dir, item[:file]))
      ensure
        OfficeConvert.define_singleton_method(:convert, converter)
      end
    end
  end

  def test_bad_crc_and_truncated_archives_are_rejected
    bytes = zip({ "a.txt" => "abc" }, compressed: false)
    damaged = bytes.dup
    damaged.setbyte(35, damaged.getbyte(35) ^ 1)
    assert_raises(RuntimeError) { ReaderArchive.entries(damaged) }
    assert_raises(RuntimeError) { ReaderArchive.entries(bytes[0...-15]) }
  end

  def test_navigation_settings_persist_order_and_independent_split_rules
    Dir.mktmpdir do |dir|
      Settings.load([])
      Settings.load_prefs(File.join(dir, "prefs.json"))
      assert_equal 7, Settings.shortcuts.size
      data = { "shortcuts" => Settings.shortcuts.reverse, "capture_paths" => ["/primary.php"], "secondary_paths" => ["/secondary.php"] }
      Settings.save_navigation(data)
      Settings.load_prefs(File.join(dir, "prefs.json"))
      assert_equal "Registro de treinamento (TR012)", Settings.shortcuts.first["label"]
      assert_equal :right, Settings.split_target("https://suite.test/primary.php?record=1")
      assert_equal :secondary, Settings.split_target("https://suite.test/secondary.php?record=2")
      assert_nil Settings.split_target("https://suite.test/ordinary.php")
      Settings.favorite_split("https://suite.test/primary.php?token=secret", :secondary)
      assert_equal :secondary, Settings.split_target("https://suite.test/primary.php?record=3")
      refute Settings.secondary_paths.join.include?("secret")
      Settings.save_navigation(data.merge("secondary_paths" => []))
      assert_nil Settings.split_target("https://suite.test/secondary.php")
      assert_raises(ArgumentError) { Settings.save_navigation(data.merge("shortcuts" => [{ "label" => "X", "url" => "javascript:alert(1)" }])) }
      assert_equal 7, Settings.shortcuts.size
    end
  end
end
