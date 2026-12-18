require "minitest/autorun"
require_relative "../lib/cdp_logger"

class SessionCookieTest < Minitest::Test
  def logger_with(response)
    logger = CdpLogger.allocate
    logger.define_singleton_method(:call) { |*| response }
    logger
  end

  def test_login_session_does_not_use_a_stale_cookie_from_another_module_path
    cookies = [
      { "name" => "se-authentication-token", "value" => "native-old", "domain" => "suite.test", "path" => "/se" },
      { "name" => "se-authentication-token", "value" => "portal-current", "domain" => "suite.test", "path" => "/softexpert", "secure" => true },
      { "name" => "unrelated", "value" => "private", "domain" => "other.test", "path" => "/" },
      { "name" => "expired", "value" => "old", "domain" => "suite.test", "path" => "/", "expires" => Time.now.to_i - 60 }
    ]
    logger = logger_with("result" => { "cookies" => cookies })
    assert_equal "se-authentication-token=portal-current", logger.session_cookie_header("https://suite.test/softexpert/login")
    assert_equal "", logger.session_cookie_header("http://suite.test/softexpert/login")
  end

  def test_unavailable_browser_is_distinct_from_a_positive_empty_cookie_jar
    assert_nil logger_with(nil).session_cookie_header("https://suite.test/softexpert/login")
    assert_nil logger_with("error" => { "message" => "Unavailable" }).session_cookie_header("https://suite.test/softexpert/login")
    assert_equal "", logger_with("result" => { "cookies" => [] }).session_cookie_header("https://suite.test/softexpert/login")
  end

  def test_tray_restores_session_cookies_before_resuming_without_extending_expiry
    cookie = { "name" => "se-authentication-token", "value" => "current", "domain" => "suite.test", "path" => "/", "session" => true, "expires" => -1, "httpOnly" => true, "secure" => true, "sameSite" => "Strict" }
    logger = logger_with("result" => { "cookies" => [cookie] })
    logger.snapshot_cookies
    logger.pause
    assert_equal "se-authentication-token=current", logger.session_cookie_header("https://suite.test/")
    commands = []
    logger.define_singleton_method(:call) { |method, params = {}| commands << [method, params]; { "result" => {} } }
    logger.instance_variable_set(:@restoring_cookies, true)
    assert logger.restore_cookies
    restored = commands.last.last[:cookies].first
    assert_equal "current", restored["value"]
    refute restored.key?("expires"), "cookie de sessão não ganha validade artificial"
    assert_equal "Strict", restored["sameSite"]
    assert restored["httpOnly"]
  end

  def test_background_cookie_changes_and_logout_are_replayed_on_restore
    logger = logger_with("result" => { "cookies" => [{ "name" => "login", "value" => "old", "domain" => "suite.test", "path" => "/", "session" => true }] })
    logger.snapshot_cookies
    logger.pause
    logger.set_cookie_params([{ name: "login", value: "new", url: "https://suite.test/", path: "/", httpOnly: true }])
    assert_equal "login=new", logger.session_cookie_header("https://suite.test/")
    logger.set_cookie_params([{ name: "login", value: "", url: "https://suite.test/", path: "/", expires: 1 }])
    assert_equal "", logger.session_cookie_header("https://suite.test/")
    params = nil
    logger.define_singleton_method(:call) { |_, value| params = value; { "result" => {} } }
    logger.instance_variable_set(:@restoring_cookies, true)
    assert logger.restore_cookies
    assert_equal 1, params[:cookies].last[:expires]
  end

  def test_failed_restore_keeps_memory_copy_for_retry
    logger = logger_with("result" => { "cookies" => [{ "name" => "login", "value" => "current", "domain" => "suite.test", "path" => "/", "session" => true }] })
    logger.snapshot_cookies
    logger.pause
    logger.instance_variable_set(:@restoring_cookies, true)
    logger.define_singleton_method(:call) { |*| { "error" => { "message" => "Unavailable" } } }
    refute logger.restore_cookies
    assert_equal "login=current", logger.session_cookie_header("https://suite.test/")
  end
end
