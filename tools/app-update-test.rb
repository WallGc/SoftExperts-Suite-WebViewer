require "minitest/autorun"
require "tmpdir"
require "json"
require_relative "../lib/app_update"

class AppUpdateTest < Minitest::Test
  def stub(object, name, value)
    original = object.method(name)
    object.define_singleton_method(name) { |*args, **kwargs| value.respond_to?(:call) ? value.call(*args, **kwargs) : value }
    yield
  ensure
    object.define_singleton_method(name, original)
  end

  def setup
    AppUpdate.instance_variable_set(:@operation, nil)
    AppUpdate.instance_variable_set(:@error, nil)
  end

  def with_install
    Dir.mktmpdir("update-controller-") do |dir|
      File.write(File.join(dir, "current.txt"), "1.6.0")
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
      launcher = lambda do |*args, **options|
        called << [args, options]
        finish.pop
        status(dir, "available")
        0
      end
      stub(HiddenProcess, :start, launcher) do
        begin
          assert AppUpdate.start
          args, options = called.pop(timeout: 5)
          assert options[:wait]
          refute_includes args, "-Install"
          refute_includes args, "-Interactive"
          assert_equal AppUpdate::SCRIPT, args[args.index("-File") + 1]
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
      stub(HiddenProcess, :start, launcher) do
        assert AppUpdate.start(interactive: true, install: true)
        args = calls.pop(timeout: 5)
        assert_includes args, "-Install"
        assert_includes args, "-Interactive"
        deadline = Time.now + 5
        sleep 0.01 while AppUpdate.instance_variable_get(:@operation) && Time.now < deadline
      end
      assert_equal "ready", AppUpdate.state[:status]
      stub(AppUpdate, :running_version, "1.7.0") { assert_equal "current", AppUpdate.state[:status] }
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
