require "minitest/autorun"
require "socket"
require_relative "../lib/dc010_engine"
require_relative "../lib/mcp_server"

class QueryConnectorTest < Minitest::Test
  def setup
    @requests, @responses = [], []
    @origin = "https://suite.test"
    @engine = DC010::Engine.new(origin: -> { @origin }, cookies: ->(*) { "session=fake" },
      transport: ->(uri, headers, body) { @requests << [uri, headers, body]; @responses.shift || json([]) })
  end

  def json(data, fingerprint: nil)
    [200, { "content-type" => "application/json", "x-request-fingerprint" => fingerprint }, JSON.generate(data)]
  end

  def document
    { "cdDocument" => 12, "cdRevision" => 13, "idDocument" => "POP-01", "nmTitle" => "Teste", "idRevision" => "02",
      "dtDocument" => 1796526000000, "newTimestamp" => 1797848986, "fgStatus" => 2, "nmDocFgStatus" => "Homologado", "idCategory" => "POP", "nmCategory" => "Procedimentos" }
  end

  def workflow(id = "22")
    { "idObject" => id, "idProcess" => "CM 001-26", "nmProcess" => "Teste", "fgStatus" => 1, "fgDeadline" => 1,
      "dhStart" => 1796526000000, "dhFinish" => nil, "dhDeadline" => 1797822000000 }
  end

  def extra(id = "22")
    { "idObject" => id, "userStart" => { "cdUserStart" => 5, "nmUserStart" => "Iniciadora" },
      "processModel" => { "cdProcessModel" => 11, "idProcessModel" => "CM-001", "nmProcessModel" => "Mudanças", "cdRevision" => 41975 },
      "revision" => { "idRevisionStatus" => "CM-001", "nmRevisionStatus" => "Em solicitação" },
      "activities" => [{ "activityName" => "Avaliar", "executorName" => "Responsável", "deadline" => 1797822000000, "hasExecuteTask" => true }],
      "attachFormatter" => { "count" => 2, "action" => "private-action", "cdAssoc" => "private-assoc" },
      "attachParams" => { "path" => "private-path" }, "attachment" => 2 }
  end

  def enqueue(rows, extras = nil, fingerprint: "server-query-handle", next_offset: nil)
    @responses.concat([json([]), json({ "success" => true, "results" => rows, "nextPageOffset" => next_offset }, fingerprint: fingerprint)])
    @responses << json(extras) if extras && !rows.empty? && fingerprint
  end

  def test_dc010_observed_filters_and_enriched_projection
    enqueue([document], [{ "cdDocument" => 12, "nmCreatedBy" => "Autora", "nmRevisionCreator" => "Revisora", "secret" => "private" }])
    result = @engine.call("pesquisar_documentos", "responsavel" => "walerson", "situacoes" => [1, 2, 3, 6],
      "criacao" => { "inicio" => "2026-12-06T00:00:00-03:00", "fim" => "2026-12-21T00:00:00-03:00" })
    assert result[:ok], result.inspect
    filters = @requests[1][2][:filters]
    assert_equal({ field: "nmAuthor", filter: [{ operator: "lk", value: "walerson" }] }, filters[0])
    assert_equal({ field: "fgStatus", filter: [{ operator: "in", value: [1, 2, 3, 6] }] }, filters[1])
    assert_equal({ field: "recentlyCreated", filter: [{ operator: "bt", unixDate: [1796526000000, 1797822000000] }] }, filters[2])
    assert_equal "server-query-handle", @requests[2][1]["x-request-fingerprint"]
    assert_equal "/machete/defaultframe/87/1100350/extra-fields", @requests[2][0].path
    row = result[:data][:documentos].first
    assert_equal "Autora", row[:autor]
    assert_equal "Revisora", row[:autor_revisao]
    assert_equal "02", row[:revisao]
    assert_equal "2026-12-06T03:00:00.000Z", row[:data_documento]
    assert_nil row[:data_criacao]
    assert_equal "Homologado", row[:situacao]
    assert result[:data][:metadados_complementares]
    %w[server-query-handle secret private newTimestamp cdRevision].each { |s| refute_includes JSON.generate(result), s }
  end

  def test_workflow_filters_and_projection_keep_roles_separate
    enqueue([workflow], [extra])
    result = @engine.call("pesquisar_workflows", "identificador" => "CM", "titulo" => "Teste", "iniciadores" => "usuario_atual",
      "inicio" => { "operador" => "gte", "periodo" => "inicio_semana" },
      "termino" => { "operador" => "gt", "data" => "2026-12-31" },
      "modelo" => { "codigo" => 11 })
    assert result[:ok], result.inspect
    assert @requests.all? { |r| r[0].path.include?("/106/201206302/") }
    assert_equal({ dhStart: "DESC" }, @requests[1][2][:orders])
    filters = @requests[1][2][:filters].to_h { |f| [f[:field], f[:filter].first] }
    assert_equal({ operator: "in", value: ["%CDUSER%"] }, filters["starter"])
    assert_equal({ operator: "gte", value: "%EARLIER_THIS_WEEK%" }, filters["dhStart"])
    assert_equal({ operator: "gt", unixDate: 1798675200000 }, filters["dhFinish"])
    assert_equal({ operator: "eq", value: { code: "@@category-field/process", value: 11 }, type: "activity", showSubRecords: false }, filters["category"])
    row = result[:data][:workflows].first
    assert_equal "Iniciadora", row[:iniciador][:nome]
    assert_equal "Responsável", row[:atividades].first[:responsavel]
    assert_equal "Em solicitação", row[:situacao_revisao][:nome]
    assert_equal 11, row[:modelo][:codigo]
    assert_equal 2, row[:quantidade_anexos]
    %w[private-action private-assoc private-path attachParams hasExecuteTask 41975 server-query-handle].each { |s| refute_includes JSON.generate(result), s }
  end

  def test_workflow_explicit_starters_today_and_date_range
    enqueue([], nil)
    result = @engine.call("pesquisar_workflows", "iniciadores" => [5, 7], "inicio" => { "periodo" => "hoje" },
      "termino" => { "operador" => "bt", "data" => "2026-12-01", "fim" => "2026-12-31T23:59:59.999-03:00" })
    assert result[:ok], result.inspect
    filters = @requests[1][2][:filters]
    assert_equal [5, 7], filters[0][:filter][0][:value]
    assert_equal "%TODAY%", filters[1][:filter][0][:value]
    assert_equal 1796083200000, filters[2][:filter][0][:unixDate][0]
    assert_equal Time.iso8601("2026-12-31T23:59:59.999-03:00").to_r * 1000, filters[2][:filter][0][:unixDate][1]
  end

  def test_missing_fingerprint_does_not_fabricate_names_or_use_old_handle
    enqueue([workflow], [extra])
    assert @engine.call("pesquisar_workflows")[:ok]
    enqueue([workflow], nil, fingerprint: nil)
    result = @engine.call("pesquisar_workflows")
    assert result[:ok]
    refute result[:data][:metadados_complementares]
    assert_nil result[:data][:workflows].first[:iniciador][:nome]
    assert_equal 5, @requests.size
    refute @requests.last[1].key?("x-request-fingerprint")
  end

  def test_extras_join_by_id_instead_of_position
    a, b = extra("22"), extra("23")
    b["userStart"]["nmUserStart"] = "Outra pessoa"
    enqueue([workflow("22"), workflow("23")], [b, a])
    result = @engine.call("pesquisar_workflows")
    assert result[:ok], result.inspect
    assert_equal ["Iniciadora", "Outra pessoa"], result[:data][:workflows].map { |w| w[:iniciador][:nome] }
  end

  def test_duplicate_extras_are_rejected
    enqueue([workflow], [extra, extra])
    result = @engine.call("pesquisar_workflows")
    assert_equal "UNEXPECTED_RESPONSE", result.dig(:error, :code)
    refute result.key?(:data)
  end

  def test_expiry_during_enrichment_returns_no_data
    enqueue([workflow])
    @responses << [401, { "content-type" => "application/json" }, "{}"]
    result = @engine.call("pesquisar_workflows")
    assert_equal "SESSION_EXPIRED", result.dig(:error, :code)
    refute result.key?(:data)
    assert result[:session][:login_required]
  end

  def test_denied_enrichment_keeps_the_authorized_search_results
    { "pesquisar_documentos" => [document, :documentos, "POP-01"], "pesquisar_workflows" => [workflow, :workflows, "CM 001-26"] }.each do |tool, (row, key, id)|
      enqueue([row])
      @responses << [403, { "content-type" => "text/html" }, "denied"]
      result = @engine.call(tool)
      assert result[:ok], result.inspect
      assert_equal [id], result[:data][key].map { |record| record[:identificador] }
      refute result[:data][:metadados_complementares]
      assert_includes result[:data][:aviso_metadados], "negou"
      assert_equal "active", result[:session][:state]
      assert_empty @responses
    end
  end

  def test_denied_search_still_returns_no_data
    @responses.concat([json([]), [403, {}, "denied"]])
    result = @engine.call("pesquisar_workflows")
    assert_equal "ACCESS_DENIED", result.dig(:error, :code)
    refute result.key?(:data)
  end

  def test_server_next_offset_wins_over_page_length
    enqueue([workflow], [extra], next_offset: 17)
    assert_equal 17, @engine.call("pesquisar_workflows", "limite" => 1)[:data][:proximo_offset]
    enqueue([workflow], [extra], next_offset: nil)
    assert_nil @engine.call("pesquisar_workflows", "limite" => 1)[:data][:proximo_offset]
  end

  def test_bad_workflow_shape_does_not_confirm_a_session
    @responses << json([document])
    result = @engine.call("pesquisar_workflows")
    assert_equal "UNEXPECTED_RESPONSE", result.dig(:error, :code)
    assert_equal 1, @requests.size
  end

  def test_session_check_can_use_workflow_permissions_independently
    result = @engine.call("verificar_sessao", "consulta" => "workflows")
    assert result[:ok]
    assert_equal "/machete/defaultframe/106/201206302/search", @requests.first[0].path
    assert_equal "INVALID_ARGUMENT", @engine.call("verificar_sessao", "consulta" => "other").dig(:error, :code)
    assert_equal 1, @requests.size
  end

  def test_route_observation_is_scoped_and_never_inherits_ui_filters
    @engine.observe("url" => "https://suite.test/machete/defaultframe/73/1100350/search", "headers" => {}, "postData" => '{"filters":[{"field":"ignored"}]}')
    enqueue([], nil)
    assert @engine.call("pesquisar_documentos")[:ok]
    assert_equal "/machete/defaultframe/73/1100350/search", @requests.last[0].path
    assert_empty @requests.last[2][:filters]
    @origin = "https://other.test"
    enqueue([], nil)
    assert @engine.call("pesquisar_documentos")[:ok]
    assert_equal "/machete/defaultframe/87/1100350/search", @requests.last[0].path
  end

  def test_fresh_dc010_engine_uses_the_query_controller_before_any_screen_is_observed
    # The old route accepted /search, then rejected /extra-fields: a successful
    # preflight alone did not reveal that the document module was the wrong controller.
    @engine = DC010::Engine.new(origin: -> { @origin }, cookies: ->(*) { "session=fake" },
      transport: ->(uri, headers, body) {
        @requests << [uri, headers, body]
        if uri.path.end_with?("/extra-fields")
          uri.path.include?("/87/1100350/") ? json([{ "cdDocument" => 12, "nmCreatedBy" => "Autora" }]) : [403, {}, "denied"]
        else
          json({ "results" => [document], "nextPageOffset" => nil }, fingerprint: "server-query-handle")
        end
      })
    result = @engine.call("pesquisar_documentos", "identificador" => "POP-01")
    assert result[:ok], result.inspect
    assert result[:data][:metadados_complementares]
    assert_equal "Autora", result[:data][:documentos].first[:autor]
    assert_equal ["/machete/defaultframe/87/1100350/search", "/machete/defaultframe/87/1100350/search", "/machete/defaultframe/87/1100350/extra-fields"], @requests.map { |request| request[0].path }
  end

  def test_identifier_suffix_is_not_silently_removed_or_interpreted_as_revision
    enqueue([], nil)
    result = @engine.call("pesquisar_documentos", "identificador" => "POP-01/02")
    assert result[:ok], result.inspect
    assert_empty result[:data][:documentos]
    assert_equal "POP-01/02", @requests[1][2][:filters].first[:filter].first[:value]
    assert_equal 2, @requests.size
  end

  def test_invalid_dates_and_ambiguous_nested_filters_are_rejected
    invalid = [
      { "inicio" => { "data" => "2026-02-30" } },
      { "inicio" => { "data" => "2026-12-01T12:00:00" } },
      { "inicio" => { "operador" => "bt", "data" => "2026-12-21", "fim" => "2026-12-01" } },
      { "inicio" => { "periodo" => "hoje", "data" => "2026-12-21" } },
      { "inicio" => { "operador" => "gt", "periodo" => "hoje" } },
      { "inicio" => { "operador" => "eq", "data" => "2026-12-01", "fim" => "2026-12-02" } },
      { "inicio" => [] }, { "titulo" => [] }, { "iniciadores" => ["5"] },
      { "modelo" => { "codigo" => 11, "url" => "https://other.test" } },
      { "modelo" => { "codigo" => 11, "incluir_subprocessos" => "false" } },
      { "modelo" => { "codigo" => -1 } }
    ]
    invalid.each do |arguments|
      before = @requests.size
      result = @engine.call("pesquisar_workflows", arguments)
      assert_equal "INVALID_ARGUMENT", result.dig(:error, :code), arguments.inspect
      assert_equal before + 1, @requests.size, "Only the preflight should run"
    end
    [[], { "inicio" => "2026-12-01" }, { "inicio" => "2026-12-21", "fim" => "2026-12-01" }].each do |creation|
      assert_equal "INVALID_ARGUMENT", @engine.call("pesquisar_documentos", "criacao" => creation).dig(:error, :code)
    end
  end

  def test_users_lookup_exposes_only_useful_fields
    @responses.concat([json([]), json([{ "cdUser" => 5, "idUser" => "ana", "nmUser" => "Ana", "password" => "private" }])])
    result = @engine.call("pesquisar_usuarios", "nome" => "Ana")
    assert result[:ok], result.inspect
    assert_equal "/machete/framework/zoom-field/user/search", @requests.last[0].path
    assert_equal "quickSearch", @requests.last[2][:filters][0][:field]
    assert_equal 5, result[:data][:usuarios][0][:codigo]
    refute_includes JSON.generate(result), "private"
  end

  def test_model_tree_is_flattened_and_searchable_without_arbitrary_payloads
    tree = [{ "code" => 5, "type" => "processType", "text" => "Grupo", "idText" => "GRP", "children" => [
      { "code" => 11, "type" => "activity", "text" => "Controle de mudanças", "idText" => "CM-001", "parentCode" => 5, "parentType" => "processType", "private" => "secret", "children" => [] }
    ] }]
    @responses.concat([json([]), json(tree)])
    result = @engine.call("listar_modelos_workflow", "nome" => "mudanças")
    assert result[:ok], result.inspect
    assert_equal "type=process", @requests.last[0].query
    assert_nil @requests.last[2], "Categories use GET"
    assert_equal 1, result[:data][:modelos].size
    assert_equal 11, result[:data][:modelos].first[:codigo]
    refute_includes JSON.generate(result), "secret"
  end

  def test_metadata_response_size_is_bounded
    large = extra
    large["activities"] = Array.new(100) { { "activityName" => "x" * 10000 } }
    enqueue([workflow], [large])
    result = @engine.call("pesquisar_workflows")
    assert_equal "RESPONSE_TOO_LARGE", result.dig(:error, :code)
    refute result.key?(:data)
  end

  def test_http_enrichment_uses_server_header_and_correct_endpoint
    server = TCPServer.new("127.0.0.1", 0)
    calls = []
    failures = Queue.new
    thread = Thread.new do
      3.times do |i|
        socket = server.accept
        first = socket.gets
        headers = {}
        while (line = socket.gets) && line != "\r\n"
          k, v = line.strip.split(":", 2); headers[k.downcase] = v.strip
        end
        body = JSON.parse(socket.read(headers.fetch("content-length", "0").to_i))
        calls << [first, headers, body]
        payload = JSON.generate(i == 0 ? [] : i == 1 ? { results: [workflow] } : [extra])
        fingerprint = i == 1 ? "X-Request-Fingerprint: server-bound-handle\r\n" : ""
        socket.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n#{fingerprint}Content-Length: #{payload.bytesize}\r\nConnection: close\r\n\r\n#{payload}")
        socket.close
      end
    rescue StandardError => error
      failures << error
    end
    origin = "http://127.0.0.1:#{server.addr[1]}"
    engine = DC010::Engine.new(origin: -> { origin }, cookies: ->(*) { "session=fake" })
    result = engine.call("pesquisar_workflows")
    assert result[:ok], result.inspect
    thread.join(3)
    assert failures.empty?, failures.size.to_s
    assert_match %r{POST /machete/defaultframe/106/201206302/extra-fields}, calls.last[0]
    assert_equal "server-bound-handle", calls.last[1]["x-request-fingerprint"]
    assert_equal "Iniciadora", result[:data][:workflows][0][:iniciador][:nome]
  ensure
    server&.close
    thread&.kill if thread&.alive?
  end
end
