require "minitest/autorun"
require "tmpdir"
require "stringio"
require_relative "../lib/dc010_engine"
require_relative "../lib/ai_bridge"
require_relative "../lib/mcp_server"
require_relative "../lib/ai_setup"
require_relative "../lib/document_text"
require_relative "../lib/dc010_documents"

class AiConnectorTest < Minitest::Test
  def setup
    @requests = []
    @responses = []
    @documents = Object.new
    @documents.define_singleton_method(:clear) {}
    @reads = []
    reads = @reads
    @documents.define_singleton_method(:list) { |record, **| reads << record; { arquivos: [] } }
    @documents.define_singleton_method(:read) { |record, args, **| reads << record; { texto: "conteúdo privado" } }
    @engine = DC010::Engine.new(origin: -> { "https://suite.test" }, cookies: ->(*) { "cookie=private" }, documents: @documents,
      transport: ->(uri, headers, body) { @requests << [uri, headers, body]; @responses.empty? ? json(rows: []) : @responses.shift })
  end

  def json(data) = [200, { "content-type" => "application/json" }, JSON.generate(data)]
  def observe(headers = { "Authorization" => "Bearer private" }, filters = [])
    @engine.observe("url" => "https://suite.test/machete/defaultframe/73/1100350/search", "method" => "POST", "headers" => headers,
      "postData" => JSON.generate(columns: DC010::Engine::COLUMNS, filters: filters))
  end
  def result_row
    { "cdDocument" => 1, "cdRevision" => 2, "idDocument" => "POP-001", "nmTitle" => "Documento", "idRevision" => "03", "nmCreatedBy" => "Autor", "secretInternal" => "hidden" }
  end
  def reference
    @responses.concat([json(rows: []), json(rows: [result_row])])
    @engine.call("pesquisar_documentos")[:data][:documentos][0][:document_ref]
  end

  def test_no_cookie_only_assumption
    @responses << [401, { "content-type" => "application/problem+json" }, '{"status":401}']
    response = @engine.call("pesquisar_documentos")
    assert_equal "SESSION_EXPIRED", response[:error][:code]
    assert_equal 1, @requests.size
  end

  def test_every_search_gets_server_preflight_and_bounded_filters
    observe
    2.times { assert @engine.call("pesquisar_documentos", "titulo" => "energia", "limite" => 7)[:ok] }
    assert_equal 4, @requests.size
    assert_equal [1, 7, 1, 7], @requests.map { |r| r[2][:pageSize] }
    assert_equal "energia", @requests[1][2][:filters][0][:filter][0][:value]
    assert_equal "nmTitle", @requests[1][2][:filters][0][:field]
    assert_equal "active", @engine.last_session[:state]
  end

  def test_suite_3_0_projection_does_not_follow_a_reduced_ui_projection
    columns = DC010::SessionContext::SEARCH_COLUMNS
    @engine.observe("url" => "https://suite.test/machete/defaultframe/87/1100350/search", "method" => "POST", "headers" => { "Authorization" => "Bearer fixture" },
      "postData" => JSON.generate(columns: ["idDocument"], filters: [{ field: "nmCreatedBy", filter: [{ operator: "lk", value: "example" }] }]))
    requests = []
    @engine.instance_variable_set(:@transport, ->(uri, headers, body) {
      requests << body
      body[:columns] == columns ? json(results: [result_row]) : [500, { "content-type" => "application/problem+json" }, '{"success":false,"message":"Unhandled match case 0"}']
    })
    result = @engine.call("pesquisar_documentos", "responsavel" => "example")
    assert result[:ok], result.inspect
    assert_equal 2, requests.size
    assert_equal "nmAuthor", requests.last[:filters].first[:field]
  end

  def test_expired_preflight_stops_search_then_recovers_after_login
    observe
    @responses << [401, { "content-type" => "application/problem+json" }, '{"status":401}']
    response = @engine.call("pesquisar_documentos")
    refute response[:ok]
    assert_equal "SESSION_EXPIRED", response[:error][:code]
    assert response[:session][:login_required]
    assert_equal 1, @requests.size
    observe("Authorization" => "Bearer renewed")
    assert @engine.call("pesquisar_documentos")[:ok]
    assert_equal 3, @requests.size
    assert_equal "Bearer renewed", @requests.last[1]["authorization"]
  end

  def test_session_can_expire_between_preflight_and_search
    observe
    @responses.concat([json(rows: []), [302, { "location" => "/login" }, ""]])
    response = @engine.call("pesquisar_documentos")
    assert_equal "SESSION_EXPIRED", response[:error][:code]
    refute response.key?(:data)
    assert_equal 2, @requests.size
  end

  def test_html_login_with_200_is_expired_but_other_html_is_unexpected
    observe
    @responses << [200, { "content-type" => "text/html" }, '<html><input type="password">login</html>']
    assert_equal "SESSION_EXPIRED", @engine.call("verificar_sessao")[:error][:code]
    @responses << [200, { "content-type" => "text/html" }, "<html>Maintenance</html>"]
    assert_equal "UNEXPECTED_RESPONSE", @engine.call("verificar_sessao")[:error][:code]
  end

  def test_permission_failure_does_not_request_login
    observe
    @responses << [403, {}, "denied"]
    response = @engine.call("pesquisar_documentos")
    assert_equal "ACCESS_DENIED", response[:error][:code]
    refute response[:session][:login_required]
    assert_equal "denied", response[:session][:state]
    assert_equal 1, @requests.size
  end

  def test_network_failure_is_distinct_and_never_returns_old_success
    observe
    assert @engine.call("verificar_sessao")[:ok]
    @engine.instance_variable_set(:@transport, ->(*) { raise SocketError, "private host" })
    response = @engine.call("pesquisar_documentos")
    assert_equal "SERVER_UNAVAILABLE", response[:error][:code]
    assert_equal "unknown", response[:session][:state]
    refute response[:session][:login_required]
    refute_includes JSON.generate(response), "private host"
  end

  def test_successful_http_status_alone_is_not_a_live_session
    observe
    @responses << json(success: false, data: [])
    assert_equal "UNEXPECTED_RESPONSE", @engine.call("verificar_sessao")[:error][:code]
    @responses << json(rows: [{ "error" => "not documents" }])
    response = @engine.call("verificar_sessao")
    refute response[:ok]
    assert_equal "unknown", response[:session][:state]
  end

  def test_new_authentication_invalidates_old_document_references
    observe
    ref = reference
    observe("Authorization" => "Bearer another-session")
    result = @engine.call("ler_arquivo", "document_ref" => ref)
    assert_equal "INVALID_REFERENCE", result[:error][:code]
    assert_empty @reads
  end

  def test_cookie_only_installation_also_invalidates_references_after_session_change
    observe({})
    cookie = "session=first"
    @engine.instance_variable_set(:@cookies, ->(*) { cookie })
    ref = reference
    cookie = "session=second"
    assert_equal "INVALID_REFERENCE", @engine.call("ler_arquivo", "document_ref" => ref)[:error][:code]
    assert_empty @reads
  end

  def test_read_and_list_are_gated_even_with_a_known_reference
    observe
    ref = reference
    @responses << [401, {}, ""]
    response = @engine.call("ler_arquivo", "document_ref" => ref)
    assert_equal "SESSION_EXPIRED", response[:error][:code]
    assert_empty @reads
    assert_equal "INVALID_REFERENCE", @engine.call("listar_arquivos", "document_ref" => ref)[:error][:code]
  end

  def test_expiry_during_local_read_discards_content
    observe
    ref = reference
    @responses.concat([json(rows: []), [401, {}, ""]])
    response = @engine.call("ler_arquivo", "document_ref" => ref)
    assert_equal 1, @reads.size
    assert_equal "SESSION_EXPIRED", response[:error][:code]
    refute_includes JSON.generate(response), "conteúdo privado"
  end

  def test_refs_and_credentials_are_not_leaked
    observe
    @responses.concat([json(rows: []), json(data: { rows: [result_row] })])
    response = @engine.call("pesquisar_documentos")
    assert response[:ok]
    ref = response[:data][:documentos][0][:document_ref]
    assert_match(/\A[a-f0-9]{32}\z/, ref)
    %w[secretInternal hidden cookie Bearer private cdDocument].each { |value| refute_includes JSON.generate(response), value }
  end

  def test_suite_3_0_responsible_filter_works_without_opening_dc010
    @engine.observe("url" => "https://suite.test/machete/workspace/tasks/count", "headers" => { "Authorization" => "Bearer portal-session" })
    assert @engine.call("pesquisar_documentos", "responsavel" => "Maria")[:ok]
    assert_equal "nmAuthor", @requests.last[2][:filters][0][:field]
    assert_equal "Bearer portal-session", @requests.last[1]["authorization"]
    observe({}, [{ "field" => "nmCreatedBy", "filter" => [] }])
    assert @engine.call("pesquisar_documentos", "responsavel" => "Maria")[:ok]
    assert_equal "nmAuthor", @requests.last[2][:filters][0][:field]
  end

  def test_cookie_session_alone_bootstraps_search_and_reader_without_observing_any_tab
    token = "a" * 36
    @engine.instance_variable_set(:@session_cookies, -> { "se-authentication-token=#{token}" })
    @engine.instance_variable_get(:@session_context).instance_variable_set(:@asset_prefix, -> { "/se/v90042/" })
    ref = reference
    assert_equal "Bearer user##{token}", @requests.last[1]["authorization"]
    assert_equal DC010::SessionContext::SEARCH_COLUMNS, @requests.last[2][:columns]
    assert @engine.call("listar_arquivos", "document_ref" => ref)[:ok]
    assert_equal "https://suite.test/se/v90042/generic/gn_eletronicfile_view/1.1/view_eletronic_file.php", @reads.last["view_prefix"]
  end

  def test_cookie_logout_and_new_login_work_without_any_dc010_event
    cookie = "se-authentication-token=#{'a' * 36}"
    @engine.instance_variable_set(:@session_cookies, -> { cookie })
    ref = reference
    calls_before = @requests.size
    cookie = ""
    result = @engine.call("ler_arquivo", "document_ref" => ref)
    assert_equal "SESSION_EXPIRED", result[:error][:code]
    assert result[:session][:login_required]
    assert_equal calls_before, @requests.size
    assert_empty @reads
    cookie = "se-authentication-token=#{'b' * 36}"
    assert @engine.call("pesquisar_documentos", "responsavel" => "Maria")[:ok]
    assert_equal "Bearer user##{'b' * 36}", @requests.last[1]["authorization"]
  end

  def test_cookie_logout_during_read_discards_the_result
    cookie = "se-authentication-token=#{'a' * 36}"
    @engine.instance_variable_set(:@session_cookies, -> { cookie })
    ref = reference
    @documents.define_singleton_method(:read) do |record, arguments, **|
      cookie = ""
      { texto: "must not be returned" }
    end
    response = @engine.call("ler_arquivo", "document_ref" => ref)
    assert_equal "SESSION_EXPIRED", response[:error][:code]
    refute_includes JSON.generate(response), "must not be returned"
  end

  def test_session_context_does_not_carry_credentials_to_a_different_server
    origin = "https://suite.test"
    context = DC010::SessionContext.new(origin: -> { origin })
    context.observe("url" => "https://suite.test/machete/workspace/tasks/count", "headers" => { "Authorization" => "Bearer private" })
    assert context.snapshot[:headers]["authorization"]
    origin = "https://other.test"
    refute context.snapshot[:headers].key?("authorization")
  end

  def test_foreign_origin_cannot_replace_credentials
    observe
    @engine.observe("url" => "https://other.test/machete/defaultframe/73/1100350/search", "method" => "POST", "headers" => { "Authorization" => "attacker" }, "postData" => '{"columns":[]}')
    assert @engine.call("verificar_sessao")[:ok]
    assert_equal "Bearer private", @requests.last[1]["authorization"]
  end

  def test_bridge_authentication_lifecycle_and_revocation
    observe
    Dir.mktmpdir do |root|
      server = AiBridge::Server.new(engine: @engine, root: root).start
      credential = server.enroll("chatgpt")
      client = AiBridge::Client.new(credential: credential)
      begin
        assert client.request("hello")["ok"]
        assert server.status[:clients].find { |c| c[:id] == "chatgpt" }[:connected]
        assert client.request("verificar_sessao")["ok"]
        descriptor = JSON.parse(File.read(File.join(root, "service.json")))
        socket = TCPSocket.new("127.0.0.1", descriptor["port"])
        socket.puts(JSON.generate(client: "chatgpt", token: "f" * 64, action: "pesquisar_documentos"))
        assert_equal "CONNECTOR_DISABLED", JSON.parse(socket.gets).dig("error", "code")
        socket.close
        server.revoke("chatgpt")
        refute server.status[:clients].find { |c| c[:id] == "chatgpt" }[:configured]
        refute client.request("ler_arquivo")["ok"]
      ensure
        client.close
        server.stop
      end
    end
  end

  def test_mcp_negotiation_errors_and_structured_session_response
    calls = []
    client = Object.new
    client.define_singleton_method(:request) { |name, args = {}| calls << name; { "ok" => false, "session" => { "state" => "expired", "login_required" => true }, "error" => { "code" => "SESSION_EXPIRED" } } }
    client.define_singleton_method(:close) {}
    messages = [
      { id: 1, method: "initialize", params: { protocolVersion: "2025-11-25" } },
      { method: "notifications/initialized" },
      { id: 2, method: "tools/list" },
      { id: 3, method: "tools/call", params: { name: "pesquisar_documentos", arguments: { titulo: "energia" } } },
      { id: 4, method: "tools/call", params: { name: "delete_everything" } },
      { id: 5, method: "tools/call", params: { name: "ler_arquivo", arguments: { document_ref: "abc", path: "C:/private" } } }
    ].map { |r| JSON.generate({ jsonrpc: "2.0", **r }) }.join("\n") + "\n"
    output = StringIO.new
    SuiteMCP.run(StringIO.new(messages), output, client: client)
    results = output.string.lines.map { |line| JSON.parse(line) }
    assert_equal "2025-11-25", results[0].dig("result", "protocolVersion")
    assert_equal AiBridge::TOOLS.sort, results[1].dig("result", "tools").map { |tool| tool["name"] }.sort
    assert results[2].dig("result", "isError")
    assert_equal "expired", results[2].dig("result", "structuredContent", "session", "state")
    assert_equal(-32602, results[3].dig("error", "code"))
    assert_equal(-32602, results[4].dig("error", "code"))
    assert_equal %w[hello pesquisar_documentos], calls
  end

  def test_setup_preserves_existing_config_makes_bundle_and_revokes_without_touching_real_apps
    Dir.mktmpdir do |root|
      source = File.join(root, "source")
      FileUtils.mkdir_p(File.join(source, "vendor"))
      File.binwrite(File.join(source, "vendor", "SESuiteMCP.exe"), "MZ fixture")
      File.binwrite(File.join(source, "vendor", "SESuiteMCPLauncher.exe"), "MZ bootstrap fixture")
      path = File.join(root, "config.toml")
      original = "model = \"example\"\n\n[mcp_servers.other]\ncommand = \"keep\"\n"
      File.binwrite(path, original)
      server = AiBridge::Server.new(engine: @engine, root: File.join(root, "ai"))
      installer = AiSetup.new(server: server, source: source, config_path: path)
      def installer.restart_chatgpt_if_running; end
      result = installer.handle("action" => "connect", "client" => "chatgpt")
      assert result[:clients].find { |c| c[:id] == "chatgpt" }[:configured]
      refute result[:clients].find { |c| c[:id] == "chatgpt" }[:connected]
      assert File.read(path).start_with?(original)
      assert_equal 1, File.read(path).scan("[mcp_servers.sesuite_webviewer]").size
      installer.handle("action" => "connect", "client" => "chatgpt")
      assert_equal 1, File.read(path).scan("[mcp_servers.sesuite_webviewer]").size
      installer.handle("action" => "disconnect", "client" => "chatgpt")
      assert_equal original, File.read(path)
      bundle = installer.handle("action" => "connect", "client" => "claude")[:path]
      entries = ReaderArchive.entries(File.binread(bundle))
      manifest = JSON.parse(entries.find { |e| e[:name] == "manifest.json" }[:body])
      assert_equal "binary", manifest.dig("server", "type")
      assert_equal "server/SESuiteMCPLauncher.exe", manifest.dig("server", "entry_point")
      refute_includes JSON.generate(manifest), JSON.parse(File.read(File.join(root, "ai/claude.json")))["token"]
      File.write(path, "[mcp_servers.sesuite_webviewer]\ncommand='manual'\n")
      assert_raises(RuntimeError) { installer.handle("action" => "connect", "client" => "chatgpt") }
      assert_includes File.read(path), "command='manual'"
    end
  end

  def test_app_release_updates_runtime_without_reinstalling_or_rewriting_clients
    Dir.mktmpdir do |root|
      source = File.join(root, "source")
      FileUtils.mkdir_p(File.join(source, "vendor"))
      host = File.join(source, "vendor/SESuiteMCP.exe")
      File.binwrite(host, "MZ version one")
      File.binwrite(File.join(source, "vendor/SESuiteMCPLauncher.exe"), "MZ stable launcher")
      config = File.join(root, "config.toml")
      server = AiBridge::Server.new(engine: @engine, root: File.join(root, "AI"))
      setup = AiSetup.new(server: server, source: source, config_path: config)
      def setup.restart_chatgpt_if_running; end
      refute setup.refresh_installed
      refute File.exist?(config)
      setup.handle("action" => "connect", "client" => "chatgpt")
      bundle = setup.handle("action" => "connect", "client" => "claude")[:path]
      config_before, bundle_before = File.binread(config), File.binread(bundle)
      runtime = File.join(root, "AI/runtime.json")
      first = JSON.parse(File.read(runtime))
      File.binwrite(host, "MZ version two")
      File.binwrite(File.join(source, "vendor/SESuiteMCPLauncher.exe"), "MZ updated launcher")
      assert setup.refresh_installed
      second = JSON.parse(File.read(runtime))
      refute_equal first["host"], second["host"]
      assert_equal Digest::SHA256.file(host).hexdigest, second["sha256"]
      assert_equal config_before, File.binread(config)
      assert_equal bundle_before, File.binread(bundle)
      assert_equal "MZ updated launcher", File.binread(File.join(root, "AI/SESuiteMCPLauncher.exe"))
      assert File.file?(first["host"]), "A running client can finish using its old host."
      backups = Dir[config + "*.bak"].size
      assert setup.refresh_installed
      assert_equal backups, Dir[config + "*.bak"].size
    end
  end

  def test_openbot_registration_is_stable_and_revocation_is_client_specific
    Dir.mktmpdir("sesuite openbot ") do |root|
      vendor = File.join(root, "vendor")
      FileUtils.mkdir_p(vendor)
      host = File.join(vendor, "SESuiteMCP.exe")
      File.binwrite(host, "MZ version one")
      File.binwrite(File.join(vendor, "SESuiteMCPLauncher.exe"), "MZ launcher")
      config = File.join(root, "config.toml")
      File.write(config, "model = 'fixture'\n")
      server = AiBridge::Server.new(engine: @engine, root: File.join(root, "Local AI")).start
      setup = AiSetup.new(server: server, source: root, config_path: config)
      claude, chatgpt = %w[claude chatgpt].map { |name| server.enroll(name) }
      other_clients = [claude, chatgpt, config].to_h { |path| [path, File.binread(path)] }
      chatgpt_client = AiBridge::Client.new(credential: chatgpt)
      assert chatgpt_client.request("hello")["ok"]

      refute setup.handle("action" => "status").key?(:openbot_registration)
      prepared = setup.handle("action" => "connect", "client" => "openbot")
      registration = prepared.fetch(:openbot_registration)
      row = -> { server.status[:clients].find { |client| client[:id] == "openbot" } }
      assert row.call[:configured]
      refute row.call[:connected]
      assert_equal "stdio", registration[:transport]
      assert_equal %w[--runtime --credential], registration.fetch(:args).values_at(0, 2)
      assert File.file?(registration[:command])
      assert File.directory?(registration[:workingDirectory])
      assert_includes registration[:workingDirectory], "Local AI"
      runtime, credential = registration.fetch(:args).values_at(1, 3)
      token = JSON.parse(File.read(credential)).fetch("token")
      refute_includes JSON.generate(prepared), token
      client = AiBridge::Client.new(credential: credential)
      assert client.request("hello")["ok"]
      assert row.call[:connected]

      first = JSON.parse(File.read(runtime)).fetch("host")
      File.binwrite(host, "MZ version two")
      assert setup.refresh_installed
      refute_equal first, JSON.parse(File.read(runtime)).fetch("host")
      assert_equal registration, setup.handle("action" => "status")[:openbot_registration]

      setup.handle("action" => "disconnect", "client" => "openbot")
      refute row.call[:configured]
      refute row.call[:connected]
      refute setup.handle("action" => "status").key?(:openbot_registration)
      refute client.request("hello")["ok"]
      assert chatgpt_client.request("hello")["ok"]

      assert_equal registration, setup.handle("action" => "connect", "client" => "openbot")[:openbot_registration]
      refute_equal token, JSON.parse(File.read(credential)).fetch("token")
      assert_equal registration, setup.handle("action" => "connect", "client" => "openbot")[:openbot_registration]
      assert client.request("hello")["ok"]
      other_clients.each { |path, before| assert_equal before, File.binread(path) }
    ensure
      client&.close
      chatgpt_client&.close
      server&.stop
    end
  end

  def test_text_extraction_rejects_entities_and_reads_fixture_docx
    assert_raises(RuntimeError) { DocumentText.xml('<!DOCTYPE x [<!ENTITY y "secret">]><x>&y;</x>') }
    Dir.mktmpdir do |root|
      path = File.join(root, "content.docx")
      File.binwrite(path, zip("word/document.xml" => '<w:document xmlns:w="w"><w:p><w:r><w:t>Documento</w:t></w:r><w:r><w:t> completo</w:t></w:r></w:p><w:p><w:r><w:t>Próxima linha</w:t></w:r></w:p></w:document>'))
      assert_equal "Documento completo\nPróxima linha", DocumentText.extract(path)
      path = File.join(root, "content.xlsx")
      File.binwrite(path, zip("xl/sharedStrings.xml" => '<sst><si><t>Nome</t></si></sst>',
        "xl/worksheets/sheet1.xml" => '<worksheet><row><c r="A1" t="s"><v>0</v></c><c r="B1"><f>2+2</f><v>4</v></c><c r="C1" t="inlineStr"><is><t>Visível</t></is></c></row></worksheet>'))
      assert_includes DocumentText.extract(path), "A1: Nome\tB1: 4\tC1: Visível"
      path = File.join(root, "content.pdf")
      stream = "BT /F1 12 Tf 72 720 Td (PDF text extraction) Tj ET"
      objects = ['<< /Type /Catalog /Pages 2 0 R >>', '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
        '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>', "<< /Length #{stream.bytesize} >>\nstream\n#{stream}\nendstream"]
      pdf = "%PDF-1.4\n".b
      offsets = objects.each_with_index.map { |obj, i| offset = pdf.bytesize; pdf << "#{i + 1} 0 obj\n#{obj}\nendobj\n"; offset }
      xref = pdf.bytesize
      pdf << "xref\n0 6\n0000000000 65535 f \n" << offsets.map { |o| format("%010d 00000 n \n", o) }.join
      pdf << "trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n#{xref}\n%%EOF\n"
      File.binwrite(path, pdf)
      assert_includes DocumentText.extract(path), "PDF text extraction"
    end
  end

  def test_real_http_engine_and_document_reader_with_expiry_during_download
    server = TCPServer.new("127.0.0.1", 0)
    origin = "http://127.0.0.1:#{server.addr[1]}"
    state = { expire_on_file: false, expired: false, paths: [], direct: false, viewer_cookies: [] }
    package = zip("document.txt" => "Texto autorizado", "metadata.ini" => "ignore")
    thread = Thread.new do
      loop do
        socket = server.accept
        line = socket.gets
        path = line.split[1]
        headers = {}
        while (line = socket.gets) && line != "\r\n"
          key, value = line.split(":", 2); headers[key.downcase] = value.strip
        end
        socket.read(headers.fetch("content-length", "0").to_i)
        state[:paths] << URI(path).path
        status, type, body = if path.include?("/search")
                               state[:expired] ? [401, "application/problem+json", '{"status":401}'] : [200, "application/json", JSON.generate(rows: [result_row])]
                             elsif path.include?("view_eletronic_file.php")
                               state[:viewer_cookies] << headers["cookie"]
                               state[:direct] ? [200, "application/octet-stream", package] : [200, "text/html", "<a href='#{origin}/doc.jnlp'>read</a>"]
                             elsif path == "/script-login"
                               [200, "text/html", "<script>window.location = '#{origin}/softexpert/login';</script>"]
                             elsif path == "/doc.jnlp"
                               args = { "arquivo" => "#{origin}/files.zip", "disablesave" => "1" }
                               [200, "application/xml", "<jnlp>#{args.map { |k, v| "<argument>#{["-#{k}=#{v}"].pack('m0')}</argument>" }.join}</jnlp>"]
                             elsif path == "/files.zip"
                               state[:expired] = true if state[:expire_on_file]
                               [200, "application/zip", package]
                             else [404, "text/plain", "not found"]
                             end
        socket.write("HTTP/1.1 #{status} OK\r\nContent-Type: #{type}\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n" + body)
        socket.close
      end
    rescue IOError, SystemCallError
      nil
    end
    engine = DC010::Engine.new(origin: -> { origin }, cookies: ->(*) { "test=session" }, documents: DC010::Documents.new(origin: -> { origin }, cookies: ->(*) { "test=session" }))
    engine.observe("url" => "#{origin}/machete/defaultframe/73/1100350/search", "method" => "POST", "headers" => { "Authorization" => "Bearer TEST##{'a' * 36}" }, "postData" => JSON.generate(columns: DC010::Engine::COLUMNS, filters: []))
    engine.observe("url" => "#{origin}/se/v90042/ui/app.js")
    search = engine.call("pesquisar_documentos")
    assert search[:ok], search.inspect
    ref = search[:data][:documentos][0][:document_ref]
    list = engine.call("listar_arquivos", "document_ref" => ref)
    assert list[:ok], list.inspect
    assert_equal ["document.txt"], list[:data][:arquivos].map { |file| file[:nome] }
    read = engine.call("ler_arquivo", "document_ref" => ref)
    assert read[:ok], read.inspect
    assert_equal ["Texto autorizado"], read[:data][:conteudos].map { |item| item[:texto] }
    assert_includes state[:viewer_cookies].last, "se-authorization-cduser=TEST"
    assert_includes state[:viewer_cookies].last, "se-authentication-token=#{'a' * 36}"
    state[:direct] = true
    direct = engine.call("ler_arquivo", "document_ref" => ref)
    assert direct[:ok], direct.inspect
    assert_equal ["Texto autorizado"], direct[:data][:conteudos].map { |item| item[:texto] }
    state[:direct] = false
    docs = DC010::Documents.new(origin: -> { origin }, cookies: ->(*) { "test=session" })
    login = assert_raises(DC010::Failure) { docs.send(:fetch, "#{origin}/script-login") }
    assert_equal "SESSION_EXPIRED", login.code
    state[:expire_on_file] = true
    expired = engine.call("ler_arquivo", "document_ref" => ref)
    assert_equal "SESSION_EXPIRED", expired[:error][:code]
    refute_includes JSON.generate(expired), "Texto autorizado"
    assert state[:paths].count { |path| path.end_with?("/search") } >= 8
  ensure
    server&.close
    thread&.join(1)
  end

  def zip(files)
    bytes = "".b; central = "".b
    files.each do |name, data|
      name, data = name.b, data.b
      crc = Zlib.crc32(data)
      central << [0x02014b50, 20, 20, 0x800, 0, 0, 0, crc, data.bytesize, data.bytesize, name.bytesize, 0, 0, 0, 0, 0, bytes.bytesize].pack("VvvvvvvVVVvvvvvVV") << name
      bytes << [0x04034b50, 20, 0x800, 0, 0, 0, crc, data.bytesize, data.bytesize, name.bytesize, 0].pack("VvvvvvVVVvv") << name << data
    end
    bytes + central + [0x06054b50, 0, 0, files.size, files.size, central.bytesize, bytes.bytesize, 0].pack("VvvvvVVv")
  end
end
