require "minitest/autorun"
require "tmpdir"
require_relative "../lib/extension_setup"

class ExtensionSetupTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  class Setup < ExtensionSetup
    attr_reader :registrations
    def initialize(root:, target:, profiles:)
      super(root: root, target: target)
      @registrations, @profiles = {}, profiles
    end
    def register_host(registry, path) = @registrations["Software\\#{registry}\\NativeMessagingHosts\\#{SessionBridge::NATIVE_NAME}"] = path
    def registry_value(_branch, path) = @registrations[path]
    def browser_executable(_id) = nil
    def profile_root(id) = File.join(@profiles, id)
  end

  def setup
    @temp = Dir.mktmpdir("extension-setup")
    @root = File.join(@temp, "source")
    FileUtils.mkdir_p(File.join(@root, "vendor"))
    File.binwrite(File.join(@root, "vendor", "SESuiteSessionHost.exe"), "fake-native-test")
    %w[edge-extension firefox-extension].each { |folder| FileUtils.cp_r(File.join(ROOT, folder), @root) }
    @setup = Setup.new(root: @root, target: File.join(@temp, "installed"), profiles: File.join(@temp, "profiles"))
  end

  def teardown
    # Diretório criado exclusivamente para este teste.
    resolved = File.expand_path(@temp)
    raise "Diretório de teste inválido" unless resolved.start_with?(File.expand_path(Dir.tmpdir) + "/") || resolved.downcase.start_with?(File.expand_path(Dir.tmpdir).downcase + "\\")
    FileUtils.remove_entry(resolved)
  end

  def test_prepares_all_browsers_and_correct_manifests_without_editing_profiles
    ExtensionSetup::BROWSERS.each do |id, spec|
      result = @setup.install(id)
      manifest = JSON.parse(File.read(File.join(result[:path], "manifest.json")))
      assert @setup.host_ready?(id), id
      assert File.file?(File.join(result[:path], "browser-config.js")), id
      assert_includes File.read(File.join(result[:path], "browser-config.js")), %Q{"id":"#{id}"}
      if spec[:firefox]
        assert_equal SessionBridge::FIREFOX_ID, manifest.dig("browser_specific_settings", "gecko", "id")
        assert manifest.dig("background", "scripts")
        refute manifest.dig("background", "service_worker")
      else
        assert_equal "background.js", manifest.dig("background", "service_worker")
        assert_equal JSON.parse(File.read(File.join(ROOT, "edge-extension", "manifest.json")))["key"], manifest["key"]
      end
    end
    assert @setup.registrations.keys.any? { |key| key.include?("Google\\Chrome") }
    assert @setup.registrations.keys.any? { |key| key.include?("Mozilla") }
  end

  def test_registry_does_not_mean_extension_installed
    @setup.install("chrome")
    row = @setup.status.find { |item| item[:id] == "chrome" }
    assert row[:host]
    assert_equal "unknown", row[:state]
  end

  def test_profile_disabled_and_old_version_are_distinguished
    folder = File.join(@setup.profile_root("chrome"), "Default")
    FileUtils.mkdir_p(folder)
    path = File.join(folder, "Secure Preferences")
    write = lambda do |state, version|
      File.write(path, JSON.generate(extensions: {settings: {SessionBridge::EXTENSION_ID => {state: state, manifest: {version: version}}}}))
    end
    write.call(0, SessionBridge::EXTENSION_VERSION)
    assert_equal "disabled", @setup.status(refresh: true).find { |item| item[:id] == "chrome" }[:state]
    write.call(1, "1.0.0")
    assert_equal "update", @setup.status(refresh: true).find { |item| item[:id] == "chrome" }[:state]
    write.call(1, SessionBridge::EXTENSION_VERSION)
    assert_equal "installed", @setup.status(refresh: true).find { |item| item[:id] == "chrome" }[:state]
    assert_equal 1, JSON.parse(File.read(path)).dig("extensions", "settings", SessionBridge::EXTENSION_ID, "state")
  end

  def test_live_connection_and_pause_override_profile_unknown
    bridge = Object.new
    entries = [{ browser: "firefox", version: SessionBridge::EXTENSION_VERSION, enabled: true, synced: true, connected: true }]
    bridge.define_singleton_method(:extension_status) { entries }
    @setup.bridge = bridge
    assert_equal "connected", @setup.status.find { |item| item[:id] == "firefox" }[:state]
    entries[0][:enabled] = false
    entries[0][:synced] = false
    assert_equal "paused", @setup.status.find { |item| item[:id] == "firefox" }[:state]
    entries[0][:connected] = false
    assert_equal "unknown", @setup.status.find { |item| item[:id] == "firefox" }[:state]
  end

  def test_update_uses_versioned_host_without_overwriting_previous_executable
    @setup.install("edge")
    first = @setup.registrations.values.first
    old_host = JSON.parse(File.read(first))["path"].tr("\\", "/")
    File.binwrite(File.join(@root, "vendor", "SESuiteSessionHost.exe"), "updated-native-test")
    @setup.install("edge")
    new_host = JSON.parse(File.read(first))["path"].tr("\\", "/")
    refute_equal old_host, new_host
    assert_equal "fake-native-test", File.binread(old_host)
    assert_equal "updated-native-test", File.binread(new_host)
  end

  def test_unknown_operation_is_rejected
    refute @setup.handle("action" => "install", "browser" => "arbitrary.exe")[:ok]
    refute @setup.handle("action" => "execute")[:ok]
  end

  def test_no_registry_installation_does_not_prepare_native_messaging
    previous = ENV["OCRAN_EXECUTABLE"]
    File.write(File.join(@temp, "installation.json"), JSON.generate(app_id: AppPaths::APP_ID, registry: false))
    ENV["OCRAN_EXECUTABLE"] = File.join(@temp, "versions", "1.2.0", "app.exe")
    assert_raises(RuntimeError) { @setup.install("edge") }
    assert_empty @setup.refresh_installed
    assert_empty @setup.registrations
  ensure
    ENV["OCRAN_EXECUTABLE"] = previous
  end

  def test_refresh_updates_only_prepared_browsers_in_the_same_folder
    result = @setup.install("edge")
    File.write(File.join(@root, "edge-extension", "popup.js"), "// updated")
    assert_empty @setup.refresh_installed
    assert_equal "// updated", File.read(File.join(result[:path], "popup.js"))
    refute File.directory?(@setup.extension_dir("chrome"))
  end
end
