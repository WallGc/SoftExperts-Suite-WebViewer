require "minitest/autorun"
require "tmpdir"
require "json"
require "fileutils"
require_relative "../lib/app_update"

class AppUpdateTest < Minitest::Test
  def stub(object, name, value)
    original = object.method(name)
    object.define_singleton_method(name) { |*args, **kwargs, &block| value.respond_to?(:call) ? value.call(*args, **kwargs, &block) : value }
    yield
  ensure
    object.define_singleton_method(name, original)
  end

  def setup
    AppUpdate.instance_variable_set(:@operation, nil)
    AppUpdate.instance_variable_set(:@error, nil)
    AppUpdate.on_progress
  end

  def with_install
    Dir.mktmpdir("update-controller-") do |dir|
      File.write(File.join(dir, "current.txt"), "1.6.0")
      FileUtils.mkdir_p(File.join(dir, "versions", "1.6.0"))
      File.write(File.join(dir, "versions", "1.6.0", "release.json"), JSON.generate(repository: "WallGc/SoftExperts-Suite-WebViewer", asset: "app.zip"))
      stub(AppPaths, :install_root, dir) do
        stub(AppUpdate, :running_version, "1.6.0") { yield dir }
      end
    end
  end

  def status(dir, state, version = "1.7.0")
    File.write(File.join(dir, "update-status.json"), JSON.generate(status: state, version: version))
  end

  def test_check_never_requests_install_and_prevents_duplicate_workers
    with_install do |dir|
      called = Queue.new
      finish = Queue.new
      checker = lambda do
        called << true
        finish.pop
        status(dir, "available")
        { status: "available", version: "1.7.0" }
      end
      stub(AppUpdate, :check_for_updates, checker) do
        stub(AppUpdate, :download_update, ->(*) { flunk "A check must not download" }) do
        begin
          assert AppUpdate.start
          assert called.pop(timeout: 5)
          assert_equal "checking", AppUpdate.state[:status]
          refute AppUpdate.start(interactive: true)
        ensure
          finish << true
          deadline = Time.now + 5
          sleep 0.01 while AppUpdate.state[:busy] && Time.now < deadline
        end
        assert_equal "available", AppUpdate.state[:status]
        assert_equal "1.6.0", File.read(File.join(dir, "current.txt"))
        end
      end
    end
  end

  def test_install_requires_interactive_confirmation_and_reports_ready
    with_install do |dir|
      status(dir, "available")
      assert_raises(ArgumentError) { AppUpdate.start(install: true) }
      calls = Queue.new
      launcher = lambda do |*args, **|
        calls << args
        File.write(File.join(dir, "current.txt"), "1.7.0")
        status(dir, "ready")
        0
      end
      checker = -> { { status: "available", version: "1.7.0", asset_name: "app.zip" } }
      download_dir = File.join(dir, "download-abc")
      FileUtils.mkdir_p(download_dir)
      package = File.join(download_dir, "app.zip")
      File.write(package, "fixture")
      stub(AppUpdate, :check_for_updates, checker) do
      stub(AppUpdate, :download_update, { package_path: package, download_dir: download_dir }) do
      stub(HiddenProcess, :start, launcher) do
        assert AppUpdate.start(interactive: true, install: true)
        args = calls.pop(timeout: 5)
        assert_includes args, "-Install"
        assert_includes args, "-Interactive"
        assert_equal package, args[args.index("-PreparedPackage") + 1]
        deadline = Time.now + 5
        sleep 0.01 while AppUpdate.instance_variable_get(:@operation) && Time.now < deadline
      end
      end
      end
      refute File.exist?(download_dir)
      assert_equal "ready", AppUpdate.state[:status]
      stub(AppUpdate, :running_version, "1.7.0") { assert_equal "current", AppUpdate.state[:status] }
    end
  end

  def test_native_check_compares_versions_and_validates_asset_origin
    with_install do |dir|
      prefix = "https://github.com/WallGc/SoftExperts-Suite-WebViewer/releases/download/v1.7.0/"
      release = { tag_name: "v1.7.0", draft: false, prerelease: false, assets: [
        { name: "app.zip", browser_download_url: prefix + "app.zip" },
        { name: "app.zip.sha256", browser_download_url: prefix + "app.zip.sha256" }
      ] }
      response = Struct.new(:code, :body)
      stub(AppUpdate, :http_get, ->(*) { response.new("200", JSON.generate(release)) }) do
        assert_equal "available", AppUpdate.check_for_updates[:status]
        assert_equal "available", AppUpdate.state[:status]
        release[:assets][0][:browser_download_url] = "https://example.org/app.zip"
        assert_equal "error", AppUpdate.check_for_updates[:status]
        release[:tag_name] = "v1.5.0"
        assert_equal "current", AppUpdate.check_for_updates[:status]
        release[:prerelease] = true
        assert_equal "error", AppUpdate.check_for_updates[:status]
      end
    end
  end

  def test_native_download_reports_bytes_and_removes_failed_downloads
    with_install do |dir|
      payload = "zip fixture"
      checksum = Digest::SHA256.hexdigest(payload)
      response_class = Struct.new(:code, :body) do
        def [](key) = body.bytesize.to_s
        def read_body; yield body; end
      end
      getter = lambda do |url, &block|
        response = response_class.new("200", url.end_with?("sha256") ? checksum : payload)
        block ? block.call(response) : response
      end
      events = []
      AppUpdate.on_progress { |event| events << event }
      stub(AppUpdate, :http_get, getter) do
        result = AppUpdate.download_update("https://example.org/app.zip", "https://example.org/app.zip.sha256", "app.zip", dir)
        refute result[:error], result[:error]
        assert_equal payload, File.binread(result[:package_path])
        assert events.any? { |event| event[:message].include?("11 B") }
        FileUtils.rm_rf(result[:download_dir])
        checksum = "0" * 64
        assert AppUpdate.download_update("https://example.org/app.zip", "https://example.org/app.zip.sha256", "app.zip", dir)[:error]
        assert_empty Dir[File.join(dir, "download-*")]
      end
    end
  end

  def test_status_handles_stale_or_malformed_update_information
    with_install do |dir|
      status(dir, "available", "1.5.0")
      assert_equal "current", AppUpdate.state[:status]
      File.write(File.join(dir, "update-status.json"), "invalid")
      refute AppUpdate.state[:busy]
    end
  end
end
