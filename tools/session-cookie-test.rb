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
end
