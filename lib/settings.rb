# config.json (mesmo formato das versões Python/Node) + tamanhos de split memorizados.

require "json"
require "uri"

module Settings
  DEFAULTS = {
    "Debug" => true,
    "Log" => true,
    "Edge Session" => true,
    "Check Updates" => true,
    "Capture Paths" => [
      "/generic/gn_selection/1.0/gn_selection.php",
      "/generic/revision/alter/revision_alter_data.php",
      "/generic/revision/critique/revision_critical_data.php",
      "/generic/revision/import_revision/import_data.php",
      "/generic/revision/iso9000/revision_stagman_data_alter.php",
      "/generic/gn_eletronicfile_view/1.1/view_eletronic_file.php",
      "/form/efms_exec_html/efms_exec_frame.php",
      "/training/tr_train/train_instructor_data.php"
    ]
  }.freeze

  EXTERNAL_SCHEMES = %w[seged softexpert urigeneric sesuite-file-net].freeze
  DEFAULT_SPLIT_RATIO = 0.70
  DEFAULT_SHORTCUTS = [
    { "label" => "Documento (DC010)", "url" => "workspace?page=1100350,73" },
    { "label" => "Inicialização (WF003)", "url" => "workspace?page=108084,104" },
    { "label" => "Workflow (WF022)", "url" => "workspace?page=201206302,104" },
    { "label" => "Ações e planos (PL001)", "url" => "workspace?page=174217134,174" },
    { "label" => "Execução de treinamento (TR009)", "url" => "workspace?page=22,129" },
    { "label" => "Planejamento de treinamento (TR007)", "url" => "workspace?page=21,129" },
    { "label" => "Registro de treinamento (TR012)", "url" => "workspace?page=41,129" }
  ].freeze

  class << self
    attr_reader :config, :config_source

    def load(dirs)
      @config = DEFAULTS.dup
      @config_source = nil
      @config_error = nil
      dirs.compact.uniq.each do |dir|
        path = File.join(dir, "config.json")
        next unless File.exist?(path)
        begin
          value = JSON.parse(File.read(path, encoding: "UTF-8"))
          raise JSON::ParserError, "A configuração deve ser um objeto JSON." unless value.is_a?(Hash)
          @config = DEFAULTS.merge(value)
          @config_source = path
          break
        rescue JSON::ParserError => e
          @config_error = "#{path}: #{e.message}"
        end
      end
      local = dirs.compact.first && File.join(dirs.compact.first, "config.local.json")
      if local && File.file?(local)
        begin
          value = JSON.parse(File.read(local, encoding: "UTF-8"))
          raise JSON::ParserError, "A configuração deve ser um objeto JSON." unless value.is_a?(Hash)
          @config = @config.merge(value)
          @config_source = local
        rescue JSON::ParserError => e
          @config_error = "#{local}: #{e.message}"
        end
      end
      @config
    end

    attr_reader :config_error

    def capture_paths = Array(pref("capture_paths") || @config["Capture Paths"]).map(&:downcase)
    def secondary_paths = Array(pref("secondary_paths")).map(&:downcase)
    def shortcuts = pref("shortcuts") || DEFAULT_SHORTCUTS

    def split_target(url)
      return if blank_or_ignored?(url)
      lower = decoded(url).downcase
      return :secondary if secondary_paths.any? { |path| lower.include?(path) }
      :right if capture_paths.any? { |path| lower.include?(path) }
    end

    def navigation_settings
      { shortcuts: shortcuts, capture_paths: capture_paths, secondary_paths: secondary_paths }
    end

    def valid_link(value)
      value = value.to_s.strip
      raise ArgumentError, "Informe um link HTTP/HTTPS ou caminho do SE Suite." if value.empty? || value.match?(/[\s\\\x00-\x1f]/)
      uri = URI.parse(value)
      if uri.scheme
        raise ArgumentError, "Use links HTTP ou HTTPS." unless %w[http https].include?(uri.scheme.downcase) && uri.host && !uri.userinfo
      elsif value.start_with?("//") || value.include?(":") || value.start_with?("#", "?")
        raise ArgumentError, "Caminho de link inválido."
      end
      value
    rescue URI::InvalidURIError
      raise ArgumentError, "Link inválido."
    end

    def save_navigation(data)
      links = data.fetch("shortcuts")
      raise ArgumentError, "Use até nove atalhos." unless links.is_a?(Array) && links.size <= 9
      links = links.map do |item|
        label = item.fetch("label").to_s.strip
        raise ArgumentError, "Informe o nome de cada atalho." if label.empty? || label.size > 100
        { "label" => label, "url" => valid_link(item.fetch("url")) }
      end
      paths = %w[capture_paths secondary_paths].to_h do |key|
        list = data.fetch(key)
        raise ArgumentError, "Lista de links inválida." unless list.is_a?(Array) && list.size <= 100
        [key, list.map { |path| valid_link(path).downcase }.uniq]
      end
      save_preferences(paths.merge("shortcuts" => links))
    end

    def favorite_split(url, target)
      uri = URI.parse(valid_link(url))
      path = uri.path.to_s
      raise ArgumentError, "Abra uma página do sistema para adicionar aos favoritos." if path.empty? || path == "/" || uri.host == "leitor.sesuite-webviewer.example"
      # workspace distingue telas pela consulta; formulários usam o caminho sem tokens temporários.
      path += "?page=#{URI.decode_www_form(uri.query.to_s).to_h['page']}" if uri.path.end_with?("/workspace") && uri.query.to_s.include?("page=")
      key = target == :secondary ? "secondary_paths" : "capture_paths"
      other = target == :secondary ? "capture_paths" : "secondary_paths"
      save_preferences(key => ((target == :secondary ? secondary_paths : capture_paths) + [path.downcase]).uniq,
                       other => (target == :secondary ? capture_paths : secondary_paths) - [path.downcase])
      path
    end
    def debug? = @config["Debug"] != false
    def log? = @config["Log"] != false

    # ---------------------------------------------------------- URLs

    def decoded(url)
      URI.decode_www_form_component(url.to_s.gsub("+", "%2B"))
    rescue ArgumentError
      url.to_s
    end

    def blank_or_ignored?(url)
      u = url.to_s.downcase
      u.empty? || u == "about:blank" || u.include?("blank.php")
    end

    def capture_path?(url)
      !split_target(url).nil?
    end

    def external_scheme?(url)
      scheme = url.to_s[/\A([a-z][a-z0-9+.\-]*):/i, 1]
      scheme && EXTERNAL_SCHEMES.include?(scheme.downcase)
    end

    # ---------------------------------------------------------- split_sizes.json

    def load_split_sizes(path)
      @split_path = path
      @split_sizes = File.exist?(path) ? (JSON.parse(File.read(path)) rescue {}) : {}
    end

    def split_keys(url)
      return [] if url.to_s.empty? || blank_or_ignored?(url)
      keys = []
      begin
        u = URI.parse(url)
        keys << "#{u.scheme}://#{u.host}#{u.port && ![80, 443].include?(u.port) ? ":#{u.port}" : ''}#{u.path}#{u.query ? "?#{u.query}" : ''}".downcase
        keys << u.path.to_s.downcase
      rescue URI::InvalidURIError
        keys << decoded(url).downcase
      end
      lower = decoded(url).downcase
      capture_paths.each { |cp| keys << cp if lower.include?(cp) }
      keys.uniq.reject(&:empty?)
    end

    def split_ratio_for(url)
      split_keys(url).each do |k|
        v = @split_sizes[k]
        return v if v.is_a?(Numeric) && v.between?(0.15, 0.85)
      end
      DEFAULT_SPLIT_RATIO
    end

    # ---------------------------------------------------------- preferences.json (ex.: modo Normal/Fast)

    def load_prefs(path)
      @prefs_path = path
      @prefs = File.exist?(path) ? (JSON.parse(File.read(path)) rescue {}) : {}
    end

    def pref(key) = (@prefs || {})[key]

    def save_pref(key, value)
      save_preferences(key => value)
    rescue SystemCallError
      nil
    end

    def save_preferences(values)
      next_prefs = (@prefs || {}).merge(values)
      if @prefs_path
        temporary = "#{@prefs_path}.tmp"
        File.write(temporary, JSON.pretty_generate(next_prefs), encoding: "UTF-8")
        File.rename(temporary, @prefs_path)
      end
      @prefs = next_prefs
    ensure
      File.delete(temporary) if temporary && File.exist?(temporary)
    end

    # ---------------------------------------------------------- permissions.json
    # Decisões de permissão do usuário, por origem + tipo: { "https://host|localizacao" => "allow" }

    def load_permissions(path)
      @perm_path = path
      @permissions = File.exist?(path) ? (JSON.parse(File.read(path)) rescue {}) : {}
    end

    def origin_of(url)
      u = URI.parse(url.to_s)
      return url.to_s.downcase unless u.scheme && u.host
      default_port = { "http" => 80, "https" => 443 }[u.scheme]
      "#{u.scheme}://#{u.host}#{u.port && u.port != default_port ? ":#{u.port}" : ''}".downcase
    rescue URI::InvalidURIError
      url.to_s.downcase
    end

    def permission_for(url, kind_name) = (@permissions || {})["#{origin_of(url)}|#{kind_name}"]

    def save_permission(url, kind_name, decision)
      (@permissions ||= {})["#{origin_of(url)}|#{kind_name}"] = decision
      write_permissions
    end

    def clear_permissions
      count = (@permissions || {}).size
      @permissions = {}
      write_permissions
      count
    end

    def write_permissions
      File.write(@perm_path, JSON.pretty_generate(@permissions)) if @perm_path
    rescue SystemCallError
      nil
    end

    def save_split_ratio(url, ratio)
      keys = split_keys(url)
      return if keys.empty?
      r = ratio.to_f.round(3).clamp(0.15, 0.85)
      keys.each { |k| @split_sizes[k] = r }
      File.write(@split_path, JSON.pretty_generate(@split_sizes))
      r
    rescue SystemCallError
      nil
    end
  end
end
