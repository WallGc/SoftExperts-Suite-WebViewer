require "minitest/autorun"
require "tmpdir"
require_relative "../lib/suite_site"
require_relative "../lib/settings"

class SuiteSiteTest < Minitest::Test
  def setup
    @probe = SuiteCompatibility.method(:probe)
    SuiteCompatibility.define_singleton_method(:probe) { |url| result(url, "compatible", "3.0.0.203") }
  end

  def teardown
    SuiteCompatibility.define_singleton_method(:probe, @probe)
  end
  def test_first_run_normalizes_and_persists_only_in_local_file
    Dir.mktmpdir("suite-site") do |root|
      refute SuiteSite.load(root)
      assert_equal SuiteSite::SETUP_URL, SuiteSite.homepage
      reply = SuiteSite.handle({ "action" => "save", "url" => " https://Suite.Example.test/softexpert/login?page=home#ignored " })
      assert reply[:ok]
      refute reply[:restart]
      assert_equal "https://suite.example.test/softexpert", SuiteSite.base_url
      assert_equal "https://suite.example.test", SuiteSite.origin
      assert_equal "suite.example.test", SuiteSite.host
      assert_equal "https://suite.example.test/softexpert/login?page=home", SuiteSite.homepage
      assert_equal [SuiteSite::FILE_NAME], Dir.children(root)
      assert SuiteSite.load(root)
      assert_equal "https://suite.example.test/softexpert", SuiteSite.base_url
    end
  end

  def test_various_deployment_roots_and_ports
    assert_equal "https://suite.example.test/softexpert", SuiteSite.normalize("suite.example.test")
    assert_equal "http://suite.example.test:8080/custom", SuiteSite.normalize("http://suite.example.test:8080/custom/workspace?page=1")
    assert_equal "https://suite.example.test/nested/softexpert", SuiteSite.normalize("https://suite.example.test/nested/softexpert/workspace?page=1")
    assert_equal "https://suite.example.test/custom", SuiteSite.normalize("https://suite.example.test/custom/")
    assert_equal "http://127.0.0.1:8080/softexpert", SuiteSite.normalize("http://127.0.0.1:8080")
  end

  def test_invalid_inputs_do_not_create_configuration
    Dir.mktmpdir("suite-site") do |root|
      SuiteSite.load(root)
      ["", "javascript:alert(1)", "file:///C:/secret", "ftp://suite.example.test", "https://user:pass@suite.example.test",
        "https://suite.example.test:99999", "https://suite.example.test/a/../b", "https://leitor.sesuite-webviewer.example", "https://LEITOR.SESUITE-WEBVIEWER.EXAMPLE", "https://suite example.test"].each do |url|
        refute SuiteSite.handle({ "action" => "save", "url" => url })[:ok], url
        refute SuiteSite.configured?, url
      end
      refute File.file?(File.join(root, SuiteSite::FILE_NAME))
    end
  end

  def test_changing_server_requires_restart_and_keeps_live_scope
    Dir.mktmpdir("suite-site") do |root|
      SuiteSite.load(root)
      SuiteSite.save("https://first.example.test/softexpert")
      reply = SuiteSite.handle({ "action" => "save", "url" => "https://second.example.test/softexpert" })
      assert reply[:ok]
      assert reply[:restart]
      assert_equal "first.example.test", SuiteSite.host
      SuiteSite.load(root)
      assert_equal "second.example.test", SuiteSite.host
    end
  end

  def test_corrupt_local_file_returns_to_onboarding
    Dir.mktmpdir("suite-site") do |root|
      File.write(File.join(root, SuiteSite::FILE_NAME), "not json")
      refute SuiteSite.load(root)
      assert SuiteSite.error
      assert_equal SuiteSite::SETUP_URL, SuiteSite.homepage
    end
  end

  def test_local_settings_override_public_defaults
    Dir.mktmpdir("suite-settings") do |root|
      File.write(File.join(root, "config.json"), '{"Log":true}')
      File.write(File.join(root, "config.local.json"), '{"Log":false}')
      Settings.load([root])
      refute Settings.log?
      assert Settings.config["Check Updates"]
    end
  end

  def test_unsupported_server_does_not_replace_saved_address
    Dir.mktmpdir do |root|
      SuiteSite.load(root)
      SuiteSite.save("https://first.example.test")
      previous = File.binread(SuiteSite.path)
      SuiteCompatibility.define_singleton_method(:probe) { |url| result(url, "unsupported", "3.1.0") }
      response = SuiteSite.handle({ "action" => "save", "url" => "https://second.example.test" })
      refute response[:ok]
      assert_includes response[:error], "3.0.x"
      assert_equal previous, File.binread(SuiteSite.path)
      assert_equal "first.example.test", SuiteSite.host
    end
  end
end
