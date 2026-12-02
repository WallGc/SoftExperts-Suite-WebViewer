# Leitor de documentos dentro do app (modo leitura), no lugar do Word/Excel/visualizador externo.
#
# Quando o SoftExpert manda baixar o lançador "URIRegister-<base64>$.exe", o nome traz o link de
# um .jnlp. O .jnlp (argumentos em base64) traz o próprio documento em -arquivo=<url>.docx.gz.
# Aqui: baixa o .jnlp e o arquivo com a sessão do app, descompacta, avisa o SoftExpert
# (notifyURL fecha o "Carregando...", auditURL registra a leitura) e deixa tudo numa pasta
# servida em https://leitor.sesuite-webviewer.example/ para lib/viewer/viewer.html exibir no painel.
# Ao fechar: checkin (libera o arquivo, como o visualizador oficial faz) e limpeza dos temporários.

require "digest"
require "digest/sha1" # explícito: Digest::SHA1 carregaria sob demanda e o OCRAN não empacotaria o sha1.so
require "fileutils"
require "json"
require "net/http"
require "openssl"
require "securerandom"
require "time"
require "tmpdir"
require "uri"
require "zlib"
require_relative "office_convert"

module DocReader
  HOST = "leitor.sesuite-webviewer.example"
  ROOT = File.join(Dir.tmpdir, "sesuite-leitor")
  VIEWER_FILES = %w[viewer.html viewer.js jszip.min.js docx-preview.min.js ssf.js excel-format.js extensions.html extensions.js setup.html setup.js settings.html settings.js].freeze

  class Error < StandardError; end

  module_function

  def viewer_url(id) = "https://#{HOST}/viewer.html?doc=#{id}"
  def viewer_page?(url) = url.to_s.start_with?("https://#{HOST}/")
  def doc_id_of(url) = url.to_s[/[?&]doc=([0-9a-f]+)/, 1]

  # Copia o visualizador para a pasta servida (a cada início, para pegar atualizações)
  def setup(src_dir)
    FileUtils.mkdir_p(ROOT)
    VIEWER_FILES.each { |f| FileUtils.cp(File.join(src_dir, f), File.join(ROOT, f)) }
    # documentos de sessões antigas (app fechado à força) com mais de 1 dia
    Dir[File.join(ROOT, "*")].each do |d|
      FileUtils.rm_rf(d) if File.directory?(d) && File.mtime(d) < Time.now - 86_400
    end
  end

  # ------------------------------------------------------------------ preparo (thread de fundo)

  # cookies: ->(url) { "a=b; c=d" } (sessão do app). Retorna a sessão (Hash) ou lança DocReader::Error.
  def prepare(jnlp_url, cookies:, log:)
    xml = http_get(jnlp_url, cookie: cookies.call(jnlp_url)).body.to_s
    args = jnlp_args(xml)
    raise Error, ".jnlp sem -arquivo (não é um documento para leitura)" if args["arquivo"].to_s.empty?

    cookie_for = ->(url) { merge_cookies(cookies.call(url), args) }
    %w[notifyURL auditURL].each do |k|
      url = args[k].to_s
      next if url.empty? || url == "false"
      Thread.new do
        res = http_get(url, cookie: cookie_for.call(url))
        log.call("LEITOR", "#{k} avisado (#{res.code})")
      rescue StandardError => e
        log.call("LEITOR", "aviso: #{k} falhou: #{e.message}")
      end
    end

    arquivo = args["arquivo"]
    log.call("LEITOR", "baixando #{arquivo.split('?').first}")
    body = http_get(arquivo, cookie: cookie_for.call(arquivo)).body.to_s.b
    path = arquivo.split("?").first
    if path.downcase.end_with?(".gz") || body.start_with?("\x1f\x8b".b)
      body = Zlib.gunzip(body)
      path = path.sub(/\.gz\z/i, "")
    end
    ext = File.extname(path).downcase
    ext = sniff(body, args["aplicativoView"].to_s) unless ext.match?(/\A\.\w{2,5}\z/) && ext != ".bin"

    vars = {}
    base = arquivo.split("?").first.sub(/\.gz\z/i, "").sub(/\.\w+\z/, "")
    begin
      exp = http_get("#{base}.exp", cookie: cookie_for.call(arquivo))
      vars = exp_vars(exp.body.to_s, utf8: args["isutf8"] == "1") if exp.is_a?(Net::HTTPSuccess)
    rescue StandardError
      nil
    end

    params = args["paramExe"].to_s.scan(/"([^"]*)"/).flatten
    doc_id = vars["IDDOCUMENT"] || vars["CDDOCUMENT"] || params[5]
    rev = vars["NMREVISION"] || vars["NRREVISION"] || params[6]
    title = vars["NMTITLE"] || vars["NMDOCUMENT"]
    display = if doc_id && title then "#{doc_id}#{rev ? " (Rev. #{rev})" : ''} - #{title}"
              elsif doc_id then "Documento #{doc_id}#{rev ? " (Rev. #{rev})" : ''}"
              else File.basename(path)
              end

    id = SecureRandom.hex(8)
    dir = File.join(ROOT, id)
    FileUtils.mkdir_p(dir)
    file = "documento#{ext}"
    File.binwrite(File.join(dir, file), body)
    flags = args.slice("disableprint", "disablesave", "disablebuttons", "permission")
    info = { title: display, name: File.basename(path), file: file, ext: ext, label: ext.delete(".").upcase,
             size: body.bytesize, flags: flags, vars: vars.reject { |k, _| k != k.upcase }, created: Time.now.iso8601 }
    info_path = File.join(dir, "info.json")

    session = { id: id, dir: dir, ext: ext, title: display, size: body.bytesize, sha1: Digest::SHA1.hexdigest(body),
                file: file, name: File.basename(path), download_allowed: download_allowed?(flags),
                checkin: args["checkin"].to_s.then { |u| u.empty? || u == "false" ? nil : u },
                temp_cleaner: args["tempCleanerUrl"].to_s.then { |u| u.empty? ? nil : u },
                cookie_for: cookie_for }

    # Formato antigo (.doc, .xls...): converte com o Word/Excel da máquina. O painel já abre
    # (bloco on_early) mostrando "convertendo" e a página atualiza sozinha quando terminar.
    if (target = OfficeConvert.target_ext(ext))
      app = target == ".pdf" ? "Word" : "Excel"
      File.write(info_path, JSON.generate(info.merge(pending: "Convertendo o arquivo #{info[:label]} com o #{app}...")))
      yield session if block_given?
      t0 = Time.now
      begin
        converted = OfficeConvert.convert(File.join(dir, file), vars: vars, password: params[0])
        info[:file] = File.basename(converted)
        info[:ext] = target
        log.call("LEITOR", format("%s convertido com o %s em %.1fs", info[:label], app, Time.now - t0))
      rescue StandardError => e
        info[:note] = e.message
        log.call("LEITOR", "não converteu #{info[:label]}: #{e.message}")
      end
    end
    File.write(info_path, JSON.generate(info))
    log.call("LEITOR", "pronto: #{display} (#{info[:label]}#{info[:ext] == ext ? '' : " -> #{info[:ext]}"}, " \
                       "#{body.bytesize} bytes, #{vars.size / 2} variáveis .exp)")
    session
  end

  # Ao fechar o leitor: checkin (como o visualizador oficial ao fechar sem alterar) + limpeza
  def cleanup(session, log:)
    return if session.nil? || session[:cleaned]
    session[:cleaned] = true
    Thread.new do
      if session[:checkin]
        url = "#{session[:checkin]}#{session[:checkin].include?('?') ? '&' : '?'}" \
              "nrsize=#{session[:size]}&nmfilehash=#{session[:sha1]}"
        begin
          res = http_get(url, cookie: session[:cookie_for].call(url))
          log.call("LEITOR", "checkin feito (#{res.code}) — #{session[:title]}")
        rescue StandardError => e
          log.call("LEITOR", "aviso: checkin falhou: #{e.message}")
        end
      end
      if session[:temp_cleaner]
        begin
          http_get(session[:temp_cleaner], cookie: session[:cookie_for].call(session[:temp_cleaner]))
        rescue StandardError
          nil
        end
      end
      FileUtils.rm_rf(session[:dir]) if session[:dir]
    end
  end

  # ------------------------------------------------------------------ helpers

  def download_allowed?(flags)
    %w[disablesave disablebuttons].none? do |key|
      !["", "0", "false"].include?(flags[key].to_s.downcase)
    end
  end

  def http_get(url, cookie: nil, limit: 5)
    uri = URI(url)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = uri.scheme == "https"
    http.verify_mode = OpenSSL::SSL::VERIFY_NONE # certificados internos, igual ao navegador do app
    http.open_timeout = 15
    http.read_timeout = 60
    req = Net::HTTP::Get.new(uri)
    req["Cookie"] = cookie if cookie && !cookie.empty?
    res = http.request(req)
    if res.is_a?(Net::HTTPRedirection) && limit.positive?
      return http_get(URI.join(url, res["location"]).to_s, cookie: cookie, limit: limit - 1)
    end
    raise Error, "HTTP #{res.code} em #{url.split('?').first}" unless res.is_a?(Net::HTTPSuccess)
    res
  end

  def b64(str)
    raw = str.to_s.strip.unpack1("m")
    utf = raw.dup.force_encoding("UTF-8")
    utf.valid_encoding? ? utf : raw.force_encoding("ISO-8859-1").encode("UTF-8")
  end

  # Argumentos "-chave=valor" (em base64) do .jnlp do SoftExpert
  def jnlp_args(xml)
    xml.scan(%r{<argument>\s*([^<]+?)\s*</argument>}i).flatten.each_with_object({}) do |a, h|
      dec = b64(a)
      next unless dec.start_with?("-") && dec.include?("=")
      key, val = dec[1..].split("=", 2)
      h[key.strip] = val.strip
    end
  end

  # Cookies da sessão + os que o .jnlp manda (mesma regra do lançador oficial)
  def merge_cookies(session_header, args)
    jar = {}
    session_header.to_s.split(/;\s*/).each { |kv| k, v = kv.split("=", 2); jar[k] = v if k && v }
    args["cookie"].to_s.split(/;\s*/).each { |kv| k, v = kv.split("=", 2); jar[k.strip] = v.to_s.strip if k && !k.strip.empty? }
    jar["se-authentication-token"] = args["se-authentication-token"] if args["se-authentication-token"].to_s != ""
    jar["se-authorization-cduser"] = args["se-authentication-user"] if args["se-authentication-user"].to_s != ""
    jar["route"] = args["route"] if args["route"].to_s != ""
    jar.map { |k, v| "#{k}=#{v}" }.join("; ")
  end

  # Variáveis do documento (.exp): linhas "CHAVE" "VALOR"
  def exp_vars(text, utf8: false)
    text = text.dup.force_encoding(utf8 ? "UTF-8" : "ISO-8859-1").encode("UTF-8", invalid: :replace, undef: :replace)
    text.each_line.with_object({}) do |line, h|
      t = line.strip
      next unless t.start_with?('"') && (sep = t.index('" "'))
      key = t[1...sep].strip
      val = t[(sep + 3)..].delete_suffix('"').gsub("#13#10", "\n").strip
      next if key.empty?
      h[key] = val
      h[key.upcase] = val
    end
  end

  def sniff(body, app_view)
    return ".pdf" if body.start_with?("%PDF")
    zip = body.start_with?("PK")
    return(zip ? ".xlsx" : ".xls") if app_view.downcase.include?("excel")
    return(zip ? ".docx" : ".doc") if app_view.downcase.include?("doc")
    zip ? ".zip" : ".bin"
  end
end
