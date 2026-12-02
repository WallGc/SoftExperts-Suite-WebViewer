require "open3"
require "stringio"
require_relative "../lib/session_bridge"

exe = ARGV.first ? File.expand_path(ARGV.first) : File.expand_path("../vendor/SESuiteSessionHost.exe", __dir__)
raise "Gere o pacote com scripts/build-browser.ps1 primeiro." unless File.file?(exe)
Dir.mktmpdir("native-host-smoke") do |dir|
  SuiteSite.load(dir)
  SuiteSite.save("https://suite.example.test/softexpert")
  descriptor = File.join(dir, "SESuiteWebViewer", "SessionBridge", "bridge.json")
  store = Object.new
  jar = []
  store.define_singleton_method(:snapshot) { jar }
  store.define_singleton_method(:replace) { |cookies, expected:| jar = SessionBridge.normalize(cookies) }
  log = Object.new
  log.define_singleton_method(:line) { |*| }
  server = SessionBridge::Server.new(store: store, log: log, path: descriptor).start
  begin
    cookie = { name: "test", value: "ficticio", domain: SuiteSite.host, path: "/", secure: true, httpOnly: true, session: true }
    payload = JSON.generate(type: "exchange", origin: SuiteSite.origin, client: "native-smoke-test-profile", cookies: [cookie])
    frame = [payload.bytesize].pack("L<") + payload
    out, error, exit_status = Open3.capture3({ "LOCALAPPDATA" => dir }, exe,
      "chrome-extension://#{SessionBridge::EXTENSION_ID}/", stdin_data: frame, binmode: true)
    raise "Host falhou: #{error}" unless exit_status.success?
    raise "Frame nativo inválido." unless out.bytesize >= 4 && out.unpack1("L<") == out.bytesize - 4
    response = JSON.parse(out[4..])
    raise "Troca nativa falhou." unless response["ok"] && response["cookies"].first["value"] == "ficticio"
    out, _, exit_status = Open3.capture3({ "LOCALAPPDATA" => dir }, exe, "chrome-extension://wrong/", stdin_data: frame, binmode: true)
    raise "Origem indevida recebeu dados." unless out.empty? && exit_status.success?
    firefox_manifest = File.join(dir, "firefox.json")
    File.write(firefox_manifest, JSON.generate(name: SessionBridge::NATIVE_NAME, type: "stdio", path: exe, allowed_extensions: [SessionBridge::FIREFOX_ID]))
    out, error, exit_status = Open3.capture3({ "LOCALAPPDATA" => dir }, exe, firefox_manifest, SessionBridge::FIREFOX_ID, stdin_data: frame, binmode: true)
    raise "Host Firefox falhou: #{error}" unless exit_status.success? && out.bytesize >= 4 && JSON.parse(out[4..])["ok"]
    out, _, exit_status = Open3.capture3({ "LOCALAPPDATA" => dir }, exe, firefox_manifest, "wrong@id", stdin_data: frame, binmode: true)
    raise "ID Firefox indevido recebeu dados." unless out.empty? && exit_status.success?
    puts "Executável nativo: Chromium e Firefox, protocolo, transporte e bloqueio de origem validados."
  ensure
    server.stop
  end
end
