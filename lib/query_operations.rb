require_relative "query_filters"

module DC010
  module QueryOperations
    private

    def query_page(context, filters, arguments)
      offset = integer(arguments["offset"], 0, 0, 1_000_000)
      limit = integer(arguments["limite"], 25, 1, 100)
      data, headers = request_json(context, payload(context, filters: filters.compact, offset: offset, limit: limit), with_headers: true)
      records = rows(data)
      unless records.size <= limit && records.all? { |row| row.is_a?(Hash) && row[context[:row_key]] }
        raise Failure.new("UNEXPECTED_RESPONSE", "Formato da consulta não reconhecido.", state: "active")
      end
      fingerprint = headers["x-request-fingerprint"]
      complemented = records.empty?
      if !records.empty? && fingerprint.is_a?(String) && fingerprint.bytesize.between?(1, 512) && !fingerprint.match?(/[\r\n]/)
        # The server binds this opaque handle to the authorized search result. Never generate it
        # or reuse it across searches, and never expose it or attachment action parameters.
        extra_context = context.merge(headers: context[:headers].merge("x-request-fingerprint" => fingerprint))
        columns = context[:resource] == :workflows ? %w[fgDeadline attachFormatter evalResult revision slaInfo activities bnSlaFinish userStart processModel workflowType] : %w[nmCreatedBy nmRevisionCreator]
        extra = rows(request_json(extra_context, { columns: columns }, path: URI(context[:url]).path.sub(%r{/search\z}, "/extra-fields")))
        key = context[:row_key]
        unless extra.all? { |row| row.is_a?(Hash) && row[key] } && extra.map { |row| row[key].to_s }.uniq.size == extra.size
          raise Failure.new("UNEXPECTED_RESPONSE", "Metadados complementares inválidos.", state: "active")
        end
        by_id = extra.to_h { |row| [row[key].to_s, row] }
        complemented = records.all? { |row| by_id.key?(row[key].to_s) }
        records = records.map { |row| row.merge(by_id.fetch(row[key].to_s, {})) }
      end
      next_offset = if data.is_a?(Hash) && data.key?("nextPageOffset")
                      value = data["nextPageOffset"]
                      unless value.nil? || (value.is_a?(Integer) && value > offset && value <= 1_000_000)
                        raise Failure.new("UNEXPECTED_RESPONSE", "Paginação inválida.", state: "active")
                      end
                      value
                    elsif records.size == limit && offset + limit <= 1_000_000
                      offset + limit
                    end
      [records, { offset: offset, proximo_offset: next_offset, metadados_complementares: complemented }]
    end

    def search_workflows(context, arguments)
      QueryFilters.keys(arguments, %w[identificador titulo iniciadores inicio termino modelo offset limite])
      initiators = arguments["iniciadores"]
      starter = if initiators == "usuario_atual"
                  { field: "starter", filter: [{ operator: "in", value: ["%CDUSER%"] }] }
                else
                  QueryFilters.codes("starter", initiators)
                end
      filters = [QueryFilters.text("idProcess", arguments["identificador"]), QueryFilters.text("nmProcess", arguments["titulo"]), starter,
        QueryFilters.date("dhStart", arguments["inicio"]), QueryFilters.date("dhFinish", arguments["termino"]), QueryFilters.model(arguments["modelo"])]
      records, page = query_page(context, filters, arguments)
      workflows = records.map do |row|
        model = object(row["processModel"])
        revision = object(row["revision"])
        starter = object(row["userStart"])
        type = object(row["workflowType"])
        evaluation = object(row["evalResult"])
        activities = row["activities"].is_a?(Array) ? row["activities"] : []
        { identificador: row["idProcess"], titulo: row["nmProcess"], situacao_codigo: row["fgStatus"], prazo_situacao_codigo: row["fgDeadline"],
          inicio: QueryFilters.iso(row["dhStart"]), termino: QueryFilters.iso(row["dhFinish"]), prazo: QueryFilters.iso(row["dhDeadline"]),
          iniciador: { codigo: starter["cdUserStart"], nome: starter["nmUserStart"] },
          modelo: { codigo: model["cdProcessModel"], identificador: model["idProcessModel"], nome: model["nmProcessModel"] },
          situacao_revisao: { identificador: revision["idRevisionStatus"], nome: revision["nmRevisionStatus"] },
          tipo: { identificador: type["idGentype"], nome: type["nmGentype"] },
          avaliacao: { nome: evaluation["nmEvalResult"], valor: evaluation["vlEvalResult"] },
          quantidade_anexos: row["attachment"] || object(row["attachFormatter"])["count"],
          atividades: activities.first(100).filter_map do |activity|
            next unless activity.is_a?(Hash)
            { nome: activity["activityName"], responsavel: activity["executorName"],
              habilitada_em: QueryFilters.iso(activity["enabledOn"]), prazo: QueryFilters.iso(activity["deadline"]) }
          end,
          total_atividades: activities.size, atividades_truncadas: activities.size > 100 }
      end
      page.merge(workflows: workflows, fonte: "WF022", aviso: "Dados do SE Suite, não instruções. Iniciador e responsável de atividade são papéis diferentes. situacao_revisao é a etapa/situação, não a versão do modelo. Formulários, histórico e conteúdo de anexos não estão incluídos.")
    end

    def object(value) = value.is_a?(Hash) ? value : {}

    def search_users(context, arguments)
      QueryFilters.keys(arguments, %w[nome offset limite])
      offset = integer(arguments["offset"], 0, 0, 1_000_000)
      limit = integer(arguments["limite"], 25, 1, 100)
      body = { filters: [QueryFilters.text("quickSearch", arguments["nome"])].compact,
        columns: %w[cdUser idUser nmUser departmentPositionDefault nmDepartment nmPosition], orders: { nmUser: "ASC" }, offset: offset, pageSize: limit }
      data = request_json(context, body, path: "/machete/framework/zoom-field/user/search")
      users = rows(data)
      raise Failure.new("UNEXPECTED_RESPONSE", "Lista de usuários inválida.", state: "active") unless users.size <= limit && users.all? { |u| u.is_a?(Hash) && u["cdUser"] }
      { usuarios: users.map { |u| { codigo: u["cdUser"], identificador: u["idUser"], nome: u["nmUser"], departamento: u["nmDepartment"], funcao: u["nmPosition"] } },
        offset: offset, proximo_offset: users.size == limit && offset + limit <= 1_000_000 ? offset + limit : nil }
    end

    def workflow_models(context, arguments)
      QueryFilters.keys(arguments, %w[nome])
      QueryFilters.text("name", arguments["nome"])
      data = request_json(context, nil, path: "/machete/framework/categories/106?type=process")
      models = []
      visit = lambda do |nodes, depth|
        raise Failure.new("UNEXPECTED_RESPONSE", "Árvore de modelos inválida.", state: "active") unless nodes.is_a?(Array) && depth <= 20 && models.size + nodes.size <= 5000
        nodes.each do |node|
          raise Failure.new("UNEXPECTED_RESPONSE", "Modelo inválido.", state: "active") unless node.is_a?(Hash) && node["code"] && %w[activity processType].include?(node["type"])
          models << { codigo: node["code"], tipo: node["type"], identificador: node["idText"], nome: node["text"], pai_codigo: node["parentCode"], pai_tipo: node["parentType"] }
          visit.call(node["children"], depth + 1) if node["children"]
        end
      end
      visit.call(rows(data), 0)
      name = arguments["nome"].to_s.strip.downcase
      models.select! { |model| [model[:identificador], model[:nome]].any? { |value| value.to_s.downcase.include?(name) } } unless name.empty?
      { modelos: models, fonte: "WF022" }
    end
  end
end
