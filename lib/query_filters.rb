require "date"
require "time"

module DC010
  # Only the fields and operators supported by the Suite 3.0 query adapter are exposed.
  module QueryFilters
    module_function

    def invalid(message)
      raise Failure.new("INVALID_ARGUMENT", message, state: "active")
    end

    def keys(arguments, allowed)
      invalid("Filtro desconhecido.") unless arguments.is_a?(Hash) && (arguments.keys - allowed).empty?
    end

    def text(field, value)
      return if value.nil? || value == ""
      invalid("Use texto com até 300 caracteres por filtro.") unless value.is_a?(String) && value.size <= 300
      value = value.strip
      { field: field, filter: [{ operator: "lk", value: value }] } unless value.empty?
    end

    def codes(field, values)
      return if values.nil?
      invalid("Informe de 1 a 100 códigos inteiros positivos.") unless values.is_a?(Array) && values.size.between?(1, 100) && values.all? { |v| v.is_a?(Integer) && v.positive? }
      { field: field, filter: [{ operator: "in", value: values.uniq }] }
    end

    def timestamp(value, local: false)
      invalid("Use uma data AAAA-MM-DD ou uma data/hora ISO 8601 com fuso horário.") unless value.is_a?(String)
      time = if value.match?(/\A\d{4}-\d{2}-\d{2}\z/)
               date = Date.iso8601(value)
               local ? Time.local(date.year, date.month, date.day) : Time.utc(date.year, date.month, date.day)
             elsif value.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,3})?(?:Z|[+-]\d{2}:\d{2})\z/)
               Date.iso8601(value[0, 10])
               Time.iso8601(value)
             else
               invalid("Use uma data AAAA-MM-DD ou uma data/hora ISO 8601 com fuso horário.")
             end
      invalid("Use um ano entre 1900 e 2100.") unless time.year.between?(1900, 2100)
      (time.to_r * 1000).to_i
    rescue ArgumentError
      invalid("Data inválida.")
    end

    def creation(value)
      return if value.nil?
      keys(value, %w[inicio fim])
      first, last = %w[inicio fim].map { |key| timestamp(value[key], local: true) }
      invalid("O fim do período deve ser igual ou posterior ao início.") if last < first
      { field: "recentlyCreated", filter: [{ operator: "bt", unixDate: [first, last] }] }
    end

    def date(field, value)
      return if value.nil?
      keys(value, %w[operador data fim periodo])
      operator = value["operador"] || "eq"
      invalid("Operador de data inválido.") unless %w[eq gt gte lt lte bt].include?(operator)
      if value.key?("periodo")
        period = { "hoje" => "%TODAY%", "inicio_semana" => "%EARLIER_THIS_WEEK%" }[value["periodo"]]
        invalid("Período relativo inválido.") unless period && %w[eq gte].include?(operator) && !value.key?("data") && !value.key?("fim")
        condition = { operator: operator, value: period }
      else
        first = timestamp(value["data"])
        if operator == "bt"
          last = timestamp(value["fim"])
          invalid("O fim do período deve ser igual ou posterior ao início.") if last < first
          first = [first, last]
        else
          invalid("Use fim somente com o operador bt.") if value.key?("fim")
        end
        condition = { operator: operator, unixDate: first }
      end
      { field: field, filter: [condition] }
    end

    def model(value)
      return if value.nil?
      keys(value, %w[codigo tipo incluir_subprocessos])
      code, type = value.values_at("codigo", "tipo")
      type ||= "activity"
      invalid("Modelo/processo inválido. Consulte listar_modelos_workflow.") unless code.is_a?(Integer) && code.positive? && %w[activity processType].include?(type)
      include_sub = value.fetch("incluir_subprocessos", false)
      invalid("incluir_subprocessos deve ser verdadeiro ou falso.") unless [true, false].include?(include_sub)
      { field: "category", filter: [{ operator: "eq", value: { code: "@@category-field/process", value: code }, type: type, showSubRecords: include_sub }] }
    end

    def iso(value)
      return nil unless value.is_a?(Numeric) && value.finite?
      Time.at(value / 1000.0).utc.iso8601(3)
    rescue ArgumentError, RangeError
      nil
    end
  end
end
