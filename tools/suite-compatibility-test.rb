require "minitest/autorun"
require "socket"
require_relative "../lib/suite_compatibility"

class SuiteCompatibilityTest < Minitest::Test
  def with_server
    server = TCPServer.new("127.0.0.1", 0)
    requests = []
    thread = Thread.new do
      loop do
        socket = server.accept
        first = socket.gets.to_s
        headers = []
        while (line = socket.gets) && line != "\r\n"; headers << line; end
        path = first.split[1].to_s
        requests << [path, headers]
        status, extra, body = case path.split("?").first
                              when "/good/login" then [200, "", '<script src="/se/v90042/ui/login.js"></script><script>SE.Data={"systemInfo":{"systemVersion":"3.0.0.203"}};</script>']
                              when "/other/login" then [200, "", '<script>{"systemVersion":"3.1.0.1"}</script>']
                              when "/missing/login" then [200, "", '<script src="/se/v90042/file.js"></script>']
                              when "/ambiguous/login" then [200, "", '{"systemVersion":"2.2.0","systemVersion":"3.0.1"}']
                              when "/redirect/login" then [302, "Location: /good/login\r\n", ""]
                              when "/sso/login" then [302, "Location: https://other.example.test/login\r\n", ""]
                              when "/loop/login" then [302, "Location: /loop/login\r\n", ""]
                              when "/error/login" then [503, "", '{"systemVersion":"3.0.1"}']
                              else [404, "", "not found"]
                              end
        socket.write("HTTP/1.1 #{status} OK\r\n#{extra}Content-Type: text/html\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
        socket.close
      end
    rescue IOError, SystemCallError
      nil
    end
    yield "http://127.0.0.1:#{server.addr[1]}", requests
  ensure
    server&.close
    thread&.join(1)
  end

  def test_accepts_only_numeric_3_0_versions
    %w[3.0.0 3.0.0.203 3.0.12.999].each { |v| assert SuiteCompatibility.supported?(v), v }
    [nil, "3.0", "3.01.0", "3.0evil", "3.0.0-beta", "2.2.0", "3.1.0", "4.0.0"].each { |v| refute SuiteCompatibility.supported?(v), v.inspect }
  end

  def test_public_login_metadata_without_authentication
    with_server do |origin, requests|
      result = SuiteCompatibility.probe(origin + "/good")
      assert result[:compatible]
      assert_equal "3.0.0.203", result[:version]
      assert_equal "/se/v90042/", result[:asset_prefix]
      refute requests.first[1].any? { |h| h.match?(/\A(?:Cookie|Authorization):/i) }
      assert_equal "/good/login?page=home", requests.first[0]
    end
  end

  def test_reader_asset_path_must_belong_to_the_configured_server
    base = URI("https://suite.test/softexpert")
    assert_nil SuiteCompatibility.find_asset_prefix('<script src="https://other.test/se/v99999/login.js"></script>', base)
    assert_nil SuiteCompatibility.find_asset_prefix('<script src="/se/v1/a.js"></script><script src="/se/v2/b.js"></script>', base)
  end

  def test_unknown_is_not_reported_as_unsupported_and_asset_path_does_not_prove_version
    with_server do |origin, _|
      assert_equal "unknown", SuiteCompatibility.probe(origin + "/missing")[:state]
      assert_equal "unknown", SuiteCompatibility.probe(origin + "/ambiguous")[:state]
      other = SuiteCompatibility.probe(origin + "/other")
      assert_equal "unsupported", other[:state]
      assert_equal "3.1.0.1", other[:version]
      refute other[:compatible]
    end
  end

  def test_redirects_stay_on_server_and_are_bounded
    with_server do |origin, requests|
      assert SuiteCompatibility.probe(origin + "/redirect")[:compatible]
      assert_equal "unknown", SuiteCompatibility.probe(origin + "/sso")[:state]
      before = requests.size
      assert_equal "unknown", SuiteCompatibility.probe(origin + "/loop")[:state]
      assert_equal 5, requests.size - before
    end
  end

  def test_server_and_network_failure_do_not_count_as_a_compatible_version
    with_server do |origin, _|
      result = SuiteCompatibility.probe(origin + "/error")
      assert_equal "unavailable", result[:state]
      refute result[:compatible]
    end
    socket = TCPServer.new("127.0.0.1", 0)
    port = socket.addr[1]; socket.close
    result = SuiteCompatibility.probe("http://127.0.0.1:#{port}/offline")
    assert_equal "unavailable", result[:state]
    refute result[:compatible]
  end
end
