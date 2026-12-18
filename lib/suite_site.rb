# Endereco escolhido no computador do usuario; nunca faz parte do pacote publico.
require "json"
require "uri"
require "fileutils"
require_relative "suite_compatibility"

module SuiteSite
  SETUP_URL = "https://leitor.sesuite-webviewer.example/setup.html"
  FILE_NAME = "site.local.json"

  class << self
    attr_reader :base_url, :error, :path, :compatibility

    def normalize(value)
      text = value.to_s.strip
      raise ArgumentError, "Informe o endereço web do SE Suite." if text.empty?
      text = "https://#{text}" unless text.include?("://")
      uri = URI.parse(text)
      unless %w[http https].include?(uri.scheme&.downcase) && uri.host &&
          uri.host.match?(/\A[a-z0-9_.-]+\z/i) && uri.host.downcase != "leitor.sesuite-webviewer.example" &&
          !uri.userinfo && !text.match?(/[\s\\]/) && uri.port.between?(1, 65535)
        raise ArgumentError, "Use um endereço HTTP ou HTTPS válido, sem usuário ou senha."
      end
      path = uri.path.to_s.gsub(%r{/+}, "/").sub(%r{/+\z}, "")
      # Aceita tanto a raiz quanto um link copiado da pagina de login/workspace.
      path = path.sub(%r{(/softexpert)(?:/.*)?\z}i, '\1')
      path = path.sub(%r{/(?:login|workspace)(?:\.php)?\z}i, "")
      path = "/softexpert" if path.empty?
      raise ArgumentError, "O endereço contém um caminho inválido." if path.split("/").any? { |part| %w[. ..].include?(part) }
      scheme = uri.scheme.downcase
      port = uri.port == { "http" => 80, "https" => 443 }[scheme] ? "" : ":#{uri.port}"
      "#{scheme}://#{uri.host.downcase}#{port}#{path}"
    rescue URI::InvalidURIError, URI::InvalidComponentError
      raise ArgumentError, "Informe um endereço web válido, por exemplo https://suite.exemplo.com/softexpert."
    end

    def load(root)
      @path = File.join(root, FILE_NAME)
      @base_url = @error = @compatibility = nil
      if File.file?(@path)
        data = JSON.parse(File.read(@path, encoding: "UTF-8"))
        raise ArgumentError, "Configuração local inválida." unless data.is_a?(Hash)
        @base_url = normalize(data.fetch("base_url"))
        @compatibility = data["compatibility"]&.transform_keys(&:to_sym) if data["compatibility"].is_a?(Hash)
      end
      configured?
    rescue JSON::ParserError, KeyError, ArgumentError, SystemCallError => e
      @base_url = nil
      @error = "Não foi possível ler o endereço salvo. Informe-o novamente. (#{e.message})"
      false
    end

    def save(value, activate: true, compatibility: nil)
      normalized = normalize(value)
      raise "Pasta de configuração não inicializada." unless @path
      FileUtils.mkdir_p(File.dirname(@path))
      temporary = "#{@path}.#{Process.pid}.tmp"
      data = { base_url: normalized }
      data[:compatibility] = compatibility if compatibility
      File.write(temporary, JSON.pretty_generate(data), encoding: "UTF-8")
      File.rename(temporary, @path)
      @base_url = normalized if activate
      @compatibility = compatibility if activate
      @error = nil
      normalized
    ensure
      File.delete(temporary) if temporary && File.exist?(temporary)
    end

    def configured? = !@base_url.nil?
    def host = configured? ? URI.parse(@base_url).host : nil
    def origin
      return unless configured?
      uri = URI.parse(@base_url)
      uri.path = ""
      uri.query = uri.fragment = nil
      uri.to_s
    end
    def info = configured? ? { "base_url" => @base_url, "host" => host, "origin" => origin } : nil
    def homepage = resolve("login?page=home")
    def resolve(url)
      return url if url.to_s.match?(/\A[a-z][a-z0-9+.-]*:/i)
      configured? ? "#{@base_url}/#{url.to_s.delete_prefix('/')}" : SETUP_URL
    end

    def verify(value)
      SuiteCompatibility.probe(normalize(value))
    end

    def handle(message, verified: nil)
      case message["action"]
      when "status"
        { type: "suite_setup", ok: true, base_url: @base_url, error: @error }
      when "save"
        next_url = normalize(message["url"])
        verified ||= verify(next_url)
        unless verified[:base_url] == next_url && verified[:compatible] && SuiteCompatibility.supported?(verified[:version])
          return { type: "suite_setup", ok: false, error: verified[:message], compatibility: verified }
        end
        restart = configured? && next_url != @base_url
        save(next_url, activate: !restart, compatibility: verified)
        { type: "suite_setup", ok: true, restart: restart, next_url: homepage, compatibility: verified }
      else
        raise ArgumentError, "Operação não reconhecida."
      end
    rescue ArgumentError, SystemCallError => e
      { type: "suite_setup", ok: false, error: e.message }
    end
  end
end
