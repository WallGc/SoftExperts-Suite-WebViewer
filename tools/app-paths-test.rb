require "minitest/autorun"
require "tmpdir"
require_relative "../lib/app_paths"

class AppPathsTest < Minitest::Test
  def test_installed_versions_share_data_root_and_preserve_custom_config
    Dir.mktmpdir("app-paths") do |root|
      File.write(File.join(root, "installation.json"), JSON.generate(app_id: AppPaths::APP_ID, registry: true))
      first = File.join(root, "versions", "1.2.0", "app.exe")
      second = File.join(root, "versions", "1.3.0", "app.exe")
      assert_equal root, AppPaths.base_dir("source", first)
      assert_equal root, AppPaths.base_dir("source", second)
      source = File.join(root, "defaults")
      FileUtils.mkdir_p(source)
      File.write(File.join(source, "config.json"), '{"Log":true}')
      AppPaths.seed_config(source, root)
      assert_equal '{"Log":true}', File.read(File.join(root, "config.json"))
      File.write(File.join(root, "config.json"), '{"Log":false}')
      AppPaths.seed_config(source, root)
      assert_equal '{"Log":false}', File.read(File.join(root, "config.json"))
    end
  end

  def test_portable_and_source_layouts
    assert_equal "source", AppPaths.base_dir("source", nil)
    assert_equal "C:/portable", AppPaths.base_dir("source", "C:/portable/app.exe")
    assert_nil AppPaths.install_root("C:/portable/app.exe")
  end
end
