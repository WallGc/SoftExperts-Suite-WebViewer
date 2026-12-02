require "minitest/autorun"
require "stringio"
require_relative "../lib/session_bridge"

class BridgeTest < Minitest::Test
  class Store
    attr_accessor :cookies
    def initialize(cookies) = @cookies = SessionBridge.normalize(cookies)
    def snapshot = Marshal.load(Marshal.dump(@cookies))
    def replace(desired, expected:)
      @cookies = SessionBridge.normalize(desired)
    end
  end

  def cookie(value, name = "session")
    { "name" => name, "value" => value, "domain" => SuiteSite.host, "path" => "/softexpert",
      "secure" => true, "httpOnly" => true, "session" => true, "sameSite" => "lax", "hostOnly" => true }
  end

  def setup
    SuiteSite.instance_variable_set(:@base_url, SuiteSite.normalize("https://suite.example.test/softexpert"))
    @store = Store.new([cookie("app")])
    @sync = SessionBridge::Coordinator.new(@store)
    @client = "test-profile-123456789"
  end

  def exchange(cookies, **extra)
    @sync.exchange({ "client" => @client, "cookies" => cookies }.merge(extra.transform_keys(&:to_s)))
  end

  def test_edge_wins_first_connection
    result = exchange([cookie("edge")])
    assert_equal "edge", @store.cookies.first["value"]
    assert result["initial"]
    assert result["ok"]
  end

  def test_empty_edge_uses_app
    result = exchange([])
    assert_equal "app", result["cookies"].first["value"]
  end

  def test_bidirectional_renewal_and_logout
    first = exchange([cookie("edge")])
    @store.cookies = [cookie("app-renewed")]
    second = exchange(first["cookies"], ack: first["ack"])
    assert_equal "app-renewed", second["cookies"].first["value"]
    third = exchange([cookie("edge-renewed")], ack: second["ack"])
    assert_equal "edge-renewed", @store.cookies.first["value"]
    exchange([], ack: third["ack"])
    assert_empty @store.cookies
  end

  def test_lost_response_does_not_restore_old_edge_cookie
    first = exchange([cookie("edge")])
    @store.cookies = [cookie("app-renewed")]
    exchange(first["cookies"], ack: first["ack"]) # resposta perdida
    result = exchange(first["cookies"], ack: first["ack"])
    assert_equal "app-renewed", result["cookies"].first["value"]
  end

  def test_partial_response_echo_does_not_override_newer_app_change
    exchange([cookie("edge")])
    @store.cookies = [cookie("renewal-1")]
    exchange([cookie("edge")])
    @store.cookies = [cookie("renewal-2")]
    result = exchange([cookie("renewal-1")]) # eco de resposta ainda não confirmada
    assert_equal "renewal-2", result["cookies"].first["value"]
  end

  def test_changes_in_different_cookies_are_merged
    first = exchange([cookie("edge"), cookie("old", "route")])
    @store.cookies = [cookie("app-new"), cookie("old", "route")]
    result = exchange([cookie("edge"), cookie("new", "route")], ack: first["ack"])
    assert_equal({ "route" => "new", "session" => "app-new" }, result["cookies"].to_h { |c| [c["name"], c["value"]] })
  end

  def test_manual_directions_include_empty_logout
    exchange([cookie("edge")])
    @store.cookies = [cookie("app-new")]
    assert_equal "app-new", exchange([cookie("edge")], mode: "app")["cookies"].first["value"]
    assert_empty exchange([], mode: "edge")["cookies"]
  end

  def test_rejects_other_hosts
    assert_raises(SessionBridge::Error) { exchange([cookie("secret").merge("domain" => "example.com")]) }
    assert_raises(SessionBridge::Error) { exchange([cookie("secret").merge("domain" => ".example.test")]) }
    assert_raises(SessionBridge::Error) { exchange([cookie("secret").merge("partitionKey" => { "topLevelSite" => "https://other.test" })]) }
    assert_equal "app", @store.cookies.first["value"]
  end

  def test_multiple_browsers_share_session_without_importing_stale_second_profile
    first = exchange([cookie("valid-edge")])
    second = @sync.exchange("client" => "another-profile-123456", "cookies" => [cookie("stale-chrome")])
    assert_equal "valid-edge", second["cookies"].first["value"]
    third = @sync.exchange("client" => "another-profile-123456", "cookies" => [cookie("chrome-renewed")], "ack" => second["ack"])
    fourth = exchange(first["cookies"], ack: first["ack"])
    assert_equal "chrome-renewed", fourth["cookies"].first["value"]
    @sync.exchange("client" => "another-profile-123456", "cookies" => [], "ack" => third["ack"])
    assert_empty exchange(fourth["cookies"], ack: fourth["ack"])["cookies"]
  end

  def test_heartbeat_distinguishes_paused_connected_and_expired
    log = Object.new
    log.define_singleton_method(:line) { |*| }
    now = 10.0
    server = SessionBridge::Server.new(store: @store, log: log, clock: -> { now })
    request = { "client" => @client, "browser" => { "id" => "firefox", "version" => "1.1.0" }, "enabled" => false }
    server.touch(request)
    status = server.extension_status.first
    assert status[:connected]
    refute status[:enabled]
    assert_equal "firefox", status[:browser]
    now += 21
    refute server.extension_status.first[:connected]
    assert_raises(SessionBridge::Error) { server.touch(request.merge("browser" => { "id" => "unknown" })) }
  end

  def test_firefox_native_caller_requires_id_and_correct_manifest
    Dir.mktmpdir("firefox-caller") do |dir|
      path = File.join(dir, "firefox.json")
      manifest = { name: SessionBridge::NATIVE_NAME, type: "stdio", allowed_extensions: [SessionBridge::FIREFOX_ID], path: File.expand_path($PROGRAM_NAME) }
      File.write(path, JSON.generate(manifest))
      assert SessionBridge::NativeProtocol.allowed_caller?(path, SessionBridge::FIREFOX_ID)
      refute SessionBridge::NativeProtocol.allowed_caller?(path, "wrong-id")
      File.write(path, JSON.generate(manifest.merge(path: File.join(dir, "other.exe"))))
      refute SessionBridge::NativeProtocol.allowed_caller?(path, SessionBridge::FIREFOX_ID)
    end
  end

  def test_preserves_flags_and_expiration
    c = cookie("persistent").merge("session" => false, "expirationDate" => Time.now.to_i + 3600, "hostOnly" => false)
    result = exchange([c])["cookies"].first
    assert result["httpOnly"]
    assert result["secure"]
    assert_equal ".#{SuiteSite.host}", result["domain"]
    assert_equal c["expirationDate"], result["expirationDate"]
    assert_equal "lax", result["sameSite"]
  end

  def test_native_protocol_validates_origin_and_unicode_framing
    fake = Object.new
    fake.define_singleton_method(:request) { |_request| { "ok" => true, "text" => "sessão ç ✓" } }
    body = JSON.generate(type: "status")
    input = StringIO.new([body.bytesize].pack("L<") + body)
    output = StringIO.new
    SessionBridge::NativeProtocol.run(input, output, origin: "chrome-extension://wrong/", client: fake)
    assert_empty output.string
    input.rewind
    SessionBridge::NativeProtocol.run(input, output, origin: "chrome-extension://#{SessionBridge::EXTENSION_ID}/", client: fake)
    bytes = output.string
    assert_equal bytes.bytesize - 4, bytes.unpack1("L<")
    assert_equal "sessão ç ✓", JSON.parse(bytes[4..])["text"]
  end

  def test_native_protocol_handles_offline_and_invalid_frames
    missing = SessionBridge::Client.new(path: File.join(Dir.tmpdir, SecureRandom.hex(12)))
    body = JSON.generate(type: "status")
    output = StringIO.new
    SessionBridge::NativeProtocol.run(StringIO.new([body.bytesize].pack("L<") + body), output,
      origin: "chrome-extension://#{SessionBridge::EXTENSION_ID}/", client: missing)
    assert JSON.parse(output.string[4..])["offline"]
    output = StringIO.new
    SessionBridge::NativeProtocol.run(StringIO.new([SessionBridge::MAX_MESSAGE + 1].pack("L<")), output,
      origin: "chrome-extension://#{SessionBridge::EXTENSION_ID}/", client: missing)
    assert_empty output.string
  end

  def test_authenticated_transport_and_descriptor_cleanup
    Dir.mktmpdir("session-bridge-test") do |dir|
      path = File.join(dir, "bridge.json")
      logger = Object.new
      logger.define_singleton_method(:line) { |*| }
      server = SessionBridge::Server.new(store: @store, log: logger, path: path).start
      begin
        descriptor = JSON.parse(File.read(path))
        refute_includes File.read(path), "session"
        client = SessionBridge::Client.new(path: path)
        assert client.request("type" => "status")["ok"]
        hello = client.request("type" => "hello", "client" => @client)
        assert_equal SuiteSite.info, hello["site"]
        assert_raises(SessionBridge::Error) { SessionBridge.normalize([cookie("foreign").merge("domain" => "other.example.test")]) }
        wrong = client.request("type" => "exchange", "origin" => "https://other.example.test", "client" => @client, "cookies" => [])
        refute wrong["ok"]
        reply = client.request("type" => "exchange", "origin" => SuiteSite.origin, "client" => @client, "cookies" => [cookie("edge")])
        assert_equal "edge", reply["cookies"].first["value"]
        socket = TCPSocket.new("127.0.0.1", descriptor["port"])
        socket.puts(JSON.generate(type: "status", token: "incorrect"))
        refute JSON.parse(socket.gets)["ok"]
        socket.close
        assert_raises(SessionBridge::Error) { SessionBridge::Server.new(store: @store, log: logger, path: path).start }
      ensure
        server.stop
      end
      refute File.exist?(path)
    end
  end
end
