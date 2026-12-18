require "json"
require "net/http"
require "openssl"
require "time"
require "timeout"
require "uri"

# Read the server's public login metadata; never execute page scripts or send credentials.
module SuiteCompatibility
  MAX_BODY = 2 * 1024 * 1024
  module_function

  def supported?(version)
    version.is_a?(String) && version.match?(/\A3\.0\.\d+(?:\.\d+)*\z/)
  end

  def inspect_page(body)
    versions = body.to_s.scan(/["']systemVersion["']\s*:\s*["']([^"']{1,80})["']/).flatten.map(&:strip).uniq
    return ["unknown", nil] unless versions.size == 1 && versions.first.match?(/\A\d+\.\d+(?:\.\d+)*\z/)
    version = versions.first
    [supported?(version) ? "compatible" : "unsupported", version]
  end

  def probe(base_url)
    base = URI(base_url)
    uri = URI("#{base_url}/login?page=home")
    asset_prefix = nil
    state, version = Timeout.timeout(12) do
      response = nil
      5.times do
        response, bytes = fetch(uri)
        if response.is_a?(Net::HTTPRedirection)
          uri = URI.join(uri.to_s, response["location"].to_s)
          # Do not chase SSO to a different organization/provider or downgrade HTTPS.
          unless uri.host == base.host && !uri.userinfo && %w[http https].include?(uri.scheme) &&
              (uri.scheme == base.scheme && uri.port == base.port || base.scheme == "http" && uri.scheme == "https" && uri.port == 443)
            break ["unknown", nil]
          end
          next
        end
        if response.is_a?(Net::HTTPSuccess)
          asset_prefix = find_asset_prefix(bytes, base)
          break inspect_page(bytes)
        end
        break ["unavailable", nil]
      end.then { |result| result.is_a?(Array) ? result : ["unknown", nil] }
    end
    result(base_url, state, version).merge(asset_prefix: state == "compatible" ? asset_prefix : nil)
  rescue Timeout::Error, SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError
    result(base_url, "unavailable", nil)
  rescue URI::InvalidURIError, ArgumentError
    result(base_url, "unknown", nil)
  end

  def find_asset_prefix(body, base)
    paths = body.to_s.scan(/["']((?:https?:\/\/[^"'<>\s]+)?\/se\/v\d+(?:\/[^"'<>\s]*)?)["']/).flatten.filter_map do |value|
      uri = URI.join(base.to_s, value)
      next unless uri.scheme == base.scheme && uri.host == base.host && uri.port == base.port
      uri.path[%r{\A/se/v\d+(?:/|\z)}]&.sub(%r{/?\z}, "/")
    rescue URI::InvalidURIError
      nil
    end.uniq
    paths.first if paths.size == 1
  end

  def result(base_url, state, version)
    message = case state
              when "compatible" then "SE Suite #{version} identificado. Versão compatível."
              when "unsupported" then "SE Suite #{version} identificado. Este WebViewer atende somente à versão 3.0.x."
              when "unavailable" then "Não foi possível acessar o SE Suite para validar a versão. Confira o endereço, a rede ou a VPN e tente novamente."
              else "Não foi possível identificar a versão do SE Suite neste endereço. É necessário confirmar uma versão 3.0.x para continuar."
              end
    { base_url: base_url, state: state, version: version, compatible: state == "compatible", checked_at: Time.now.utc.iso8601, message: message }
  end

  def fetch(uri)
    http = Net::HTTP.new(uri.host, uri.port, nil)
    http.use_ssl = uri.scheme == "https"
    # Same intranet certificate policy as WebView2, restricted to the configured host.
    http.verify_mode = OpenSSL::SSL::VERIFY_NONE if http.use_ssl?
    http.open_timeout, http.read_timeout, http.write_timeout = 4, 5, 4
    request = Net::HTTP::Get.new(uri)
    request["Accept"] = "text/html,application/json"
    request["Cache-Control"] = "no-cache"
    body = "".b
    http.request(request) do |response|
      response.read_body do |chunk|
        body << chunk
        raise IOError, "Login metadata too large" if body.bytesize > MAX_BODY
      end
      return [response, body]
    end
  end
end
