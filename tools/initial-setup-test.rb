require "minitest/autorun"
require "tmpdir"
require "timeout"
require_relative "../lib/initial_setup"

class InitialSetupTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  CHILD = Win32.fn(Win32::USER32, "GetDlgItem", [Win32::V, Win32::I], Win32::V)
  VISIBLE = Win32.fn(Win32::USER32, "IsWindowVisible", [Win32::V], Win32::I)

  def drive(wizard, &action)
    Thread.new do
      Timeout.timeout(10) do
        sleep 0.01 until wizard.hwnd && VISIBLE.call(wizard.hwnd) != 0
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
        assert VISIBLE.call(wizard.hwnd) != 0
        Win32.call(:SetWindowTextW, input, Win32.wstr("https://suite.example.test/softexpert/login?page=home"))
        Win32.call(:SendMessageW, wizard.hwnd, 0x111, InitialSetup::SAVE_ID, 0)
      end
      assert wizard.show
      worker.value
      assert_equal "https://suite.example.test/softexpert", SuiteSite.base_url
      assert_equal [SuiteSite::FILE_NAME], Dir.children(root)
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

  def test_existing_configuration_skips_the_form
    Dir.mktmpdir("sesuite-first-run") do |root|
      SuiteSite.load(root)
      SuiteSite.save("https://suite.example.test")
      assert InitialSetup.run(icon_path: File.join(ROOT, "icon.ico"))
      assert_browser_not_loaded
    end
  end
end
