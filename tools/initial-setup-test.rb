require "minitest/autorun"
require "tmpdir"
require "timeout"
require_relative "../lib/initial_setup"

class InitialSetupTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  CHILD = Win32.fn(Win32::USER32, "GetDlgItem", [Win32::V, Win32::I], Win32::V)
  VISIBLE = Win32.fn(Win32::USER32, "IsWindowVisible", [Win32::V], Win32::I)

  def setup
    @probe = SuiteCompatibility.method(:probe)
    SuiteCompatibility.define_singleton_method(:probe) { |url| result(url, "compatible", "3.0.0.203") }
    @native_call = Win32.method(:call)
    native = @native_call
    shown = @shown = Queue.new
    Win32.define_singleton_method(:call) do |name, *args|
      next native.call(name, *args) unless %i[ShowWindow SetForegroundWindow].include?(name)
      shown << true if name == :ShowWindow
      0
    end
  end

  def teardown
    SuiteCompatibility.define_singleton_method(:probe, @probe)
    Win32.define_singleton_method(:call, @native_call)
  end

  def drive(wizard, &action)
    Thread.new do
      Timeout.timeout(10) do
        sleep 0.01 until wizard.instance_variable_get(:@form_ready)
        input = CHILD.call(wizard.hwnd, InitialSetup::INPUT_ID)
        action.call(input)
      end
    rescue Exception
      Win32.call(:PostMessageW, wizard.hwnd, 0x10, 0, 0) if wizard.hwnd
      raise
    end
  end

  def assert_browser_not_loaded
    assert_empty $LOADED_FEATURES.grep(%r{[/\\]lib[/\\](?:browser|webview2|cdp_logger)\.rb\z})
  end

  def test_native_form_validates_and_saves_before_browser_is_loaded
    Dir.mktmpdir("sesuite-first-run") do |root|
      SuiteSite.load(root)
      wizard = InitialSetup.new(icon_path: File.join(ROOT, "icon.ico"))
      worker = drive(wizard) do |input|
        assert_browser_not_loaded
        Win32.call(:SetWindowTextW, input, Win32.wstr("javascript:alert(1)"))
        Win32.call(:SendMessageW, wizard.hwnd, 0x111, InitialSetup::SAVE_ID, 0)
        refute SuiteSite.configured?
        refute File.exist?(File.join(root, SuiteSite::FILE_NAME))
        refute wizard.instance_variable_get(:@closed)
        Win32.call(:SetWindowTextW, input, Win32.wstr("https://suite.example.test/softexpert/login?page=home"))
        Win32.call(:SendMessageW, wizard.hwnd, 0x111, InitialSetup::SAVE_ID, 0)
      end
      assert wizard.show
      worker.value
      assert_equal "https://suite.example.test/softexpert", SuiteSite.base_url
      assert_equal [SuiteSite::FILE_NAME], Dir.children(root)
      assert_equal 1, @shown.size
      assert_browser_not_loaded
    end
  end

  def test_cancel_does_not_create_data_or_configuration
    Dir.mktmpdir("sesuite-first-run") do |root|
      SuiteSite.load(root)
      wizard = InitialSetup.new(icon_path: File.join(ROOT, "icon.ico"))
      worker = drive(wizard) { Win32.call(:SendMessageW, wizard.hwnd, 0x111, InitialSetup::CANCEL_ID, 0) }
      refute wizard.show
      worker.value
      assert_empty Dir.children(root)
      assert_browser_not_loaded
    end
  end

  def test_enter_saves_from_address_field
    Dir.mktmpdir("sesuite-first-run") do |root|
      SuiteSite.load(root)
      wizard = InitialSetup.new(icon_path: File.join(ROOT, "icon.ico"))
      worker = drive(wizard) do |input|
        Win32.call(:SetWindowTextW, input, Win32.wstr("https://suite.example.test"))
        Win32.call(:PostMessageW, input, 0x100, 0x0D, 0)
        sleep 0.01 until SuiteSite.configured?
      end
      assert wizard.show
      worker.value
      assert SuiteSite.configured?
    end
  end

  def test_existing_configuration_is_rechecked_before_opening_browser
    Dir.mktmpdir("sesuite-first-run") do |root|
      SuiteSite.load(root)
      SuiteSite.save("https://suite.example.test")
      assert InitialSetup.run(icon_path: File.join(ROOT, "icon.ico"))
      assert_browser_not_loaded
      assert_equal "3.0.0.203", SuiteSite.compatibility[:version]
      assert_empty @shown, "A configuração não pode piscar quando o endereço salvo é válido"
    end
  end

  def test_slow_recheck_reveals_the_window_while_waiting
    shown = @shown
    SuiteCompatibility.define_singleton_method(:probe) do |url|
      Timeout.timeout(5) { sleep 0.01 while shown.empty? }
      result(url, "compatible", "3.0.0.203")
    end
    Dir.mktmpdir("sesuite-first-run") do |root|
      SuiteSite.load(root)
      SuiteSite.save("https://suite.example.test")
      assert InitialSetup.new(icon_path: File.join(ROOT, "icon.ico"), auto_check: true, reveal_after: 0.05).show
      assert_equal 1, @shown.size
    end
  end

  def test_unsupported_version_is_blocked_and_form_can_be_cancelled
    SuiteCompatibility.define_singleton_method(:probe) { |url| result(url, "unsupported", "3.1.0") }
    Dir.mktmpdir("sesuite-first-run") do |root|
      SuiteSite.load(root)
      wizard = InitialSetup.new(icon_path: File.join(ROOT, "icon.ico"))
      worker = drive(wizard) do |input|
        Win32.call(:SetWindowTextW, input, Win32.wstr("https://suite.example.test"))
        Win32.call(:SendMessageW, wizard.hwnd, 0x111, InitialSetup::SAVE_ID, 0)
        sleep 0.01 until !wizard.instance_variable_get(:@checking)
        refute SuiteSite.configured?
        refute File.exist?(File.join(root, SuiteSite::FILE_NAME))
        Win32.call(:SendMessageW, wizard.hwnd, 0x111, InitialSetup::CANCEL_ID, 0)
      end
      refute wizard.show
      worker.value
    end
  end

  def test_cancel_during_verification_does_not_save_late_result
    started = Queue.new
    release = Queue.new
    SuiteCompatibility.define_singleton_method(:probe) { |url| started << true; release.pop; result(url, "compatible", "3.0.0.203") }
    Dir.mktmpdir("sesuite-first-run") do |root|
      SuiteSite.load(root)
      wizard = InitialSetup.new(icon_path: File.join(ROOT, "icon.ico"))
      worker = drive(wizard) do |input|
        Win32.call(:SetWindowTextW, input, Win32.wstr("https://suite.example.test"))
        Win32.call(:SendMessageW, wizard.hwnd, 0x111, InitialSetup::SAVE_ID, 0)
        started.pop
        Win32.call(:SendMessageW, wizard.hwnd, 0x111, InitialSetup::CANCEL_ID, 0)
      end
      refute wizard.show
      worker.value
      release << true
      sleep 0.05
      refute SuiteSite.configured?
      refute File.exist?(File.join(root, SuiteSite::FILE_NAME))
    end
  end

  def test_existing_server_upgraded_outside_3_0_cannot_start_the_app
    checked = Queue.new
    SuiteCompatibility.define_singleton_method(:probe) { |url| checked << true; result(url, "unsupported", "4.0.0") }
    Dir.mktmpdir do |root|
      SuiteSite.load(root)
      SuiteSite.save("https://suite.example.test")
      previous = File.binread(SuiteSite.path)
      wizard = InitialSetup.new(icon_path: File.join(ROOT, "icon.ico"), auto_check: true)
      worker = drive(wizard) do |_input|
        checked.pop
        sleep 0.01 while wizard.instance_variable_get(:@checking)
        Win32.call(:SendMessageW, wizard.hwnd, 0x111, InitialSetup::CANCEL_ID, 0)
      end
      refute wizard.show
      worker.value
      assert_equal previous, File.binread(SuiteSite.path)
      assert_equal 1, @shown.size, "O erro precisa aparecer para o usuário"
      assert_browser_not_loaded
    end
  end
end
