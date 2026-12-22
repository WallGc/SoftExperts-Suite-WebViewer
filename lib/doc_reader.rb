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
require_relative "reader_archive"

module DocReader
  HOST = "leitor.sesuite-webviewer.example"
  AUXILIARY_EXTS = %w[.ini .exp].freeze
  ROOT = File.join(Dir.tmpdir, "sesuite-leitor")
  VIEWER_FILES = %w[viewer.html viewer.js jszip.min.js docx-preview.min.js ssf.js excel-format.js extensions.html extensions.js setup.html setup.js settings.html settings.js update.html update.js brands/claude.svg brands/chatgpt.svg brands/openbot.svg].freeze

  class Error < StandardError; end

  module_function

  def viewer_url(id) = "https://#{HOST}/viewer.html?doc=#{id}"
  def viewer_page?(url) = url.to_s.start_with?("https://#{HOST}/")
  def doc_id_of(url) = url.to_s[/[?&]doc=([0-9a-f]+)/, 1]

  # Copia o visualizador para a pasta servida (a cada início, para pegar atualizações)
  def setup(src_dir)
    FileUtils.mkdir_p(ROOT)
    VIEWER_FILES.each do |relative_path|
      destination = File.join(ROOT, relative_path)
      FileUtils.mkdir_p(File.dirname(destination))
      FileUtils.cp(File.join(src_dir, relative_path), destination)
    end
    # Documentos de sessões antigas têm diretórios com o ID hexadecimal de 16 caracteres.
    Dir[File.join(ROOT, "*")].each do |d|
      next unless File.basename(d).match?(/\A[0-9a-f]{16}\z/)
      FileUtils.rm_rf(d) if File.directory?(d) && File.mtime(d) < Time.now - 86_400
    end
  end

  # ------------------------------------------------------------------ preparo (thread de fundo)

  # cookies: ->(url) { "a=b; c=d" } (sessão do app). Retorna a sessão (Hash) ou lança DocReader::Error.
  # convert: false entrega só os originais, sem abrir o Word/Excel (download pelo conector de IA).
  def prepare(jnlp_url, cookies:, log:, fetch: nil, convert: true)
    fetch ||= method(:http_get)
    xml = fetch.call(jnlp_url, cookie: cookies.call(jnlp_url)).body.to_s
    args = jnlp_args(xml)
    raise Error, ".jnlp sem -arquivo (não é um documento para leitura)" if args["arquivo"].to_s.empty?

    cookie_for = ->(url) { merge_cookies(cookies.call(url), args) }
    %w[notifyURL auditURL].each do |k|
      url = args[k].to_s
      next if url.empty? || url == "false"
      Thread.new do
        res = fetch.call(url, cookie: cookie_for.call(url))
        log.call("LEITOR", "#{k} avisado (#{res.code})")
      rescue StandardError => e
        log.call("LEITOR", "aviso: #{k} falhou: #{e.message}")
      end
    end

    arquivo = args["arquivo"]
    log.call("LEITOR", "baixando #{arquivo.split('?').first}")
    body = fetch.call(arquivo, cookie: cookie_for.call(arquivo)).body.to_s.b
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
      exp = fetch.call("#{base}.exp", cookie: cookie_for.call(arquivo))
      vars = exp_vars(exp.body.to_s, utf8: args["isutf8"] == "1") if exp.is_a?(Net::HTTPSuccess)
    rescue StandardError
      nil
    end

    params = args["paramExe"].to_s.scan(/"([^"]*)"/).flatten
    display = document_title(vars, params[5]) || File.basename(path)

    id = SecureRandom.hex(8)
    dir = File.join(ROOT, id)
    FileUtils.mkdir_p(dir)
    flags = args.slice("disableprint", "disablesave", "disablebuttons", "permission")
    session = { id: id, dir: dir, ext: ext, title: display, size: body.bytesize, sha1: Digest::SHA1.hexdigest(body),
                download_allowed: download_allowed?(flags), selected: 0, password: params[0],
                checkin: args["checkin"].to_s.then { |u| u.empty? || u == "false" ? nil : u },
                temp_cleaner: args["tempCleanerUrl"].to_s.then { |u| u.empty? ? nil : u },
                cookie_for: cookie_for, fetch: fetch }
    populate(session, body, name: File.basename(path), ext: ext, flags: flags, vars: vars,
             password: params[0], log: log, convert: convert) { |early| yield early if block_given? }

    session
  rescue StandardError
    FileUtils.rm_rf(dir) if dir
    raise
  end

  # Arquivos de um pacote são expostos individualmente; o download preserva os bytes originais.
  def populate(session, body, name:, ext:, flags: {}, vars: {}, password: nil, log:, convert: true)
    entries = ext == ".zip" ? ReaderArchive.entries(body) : [{ name: name, body: body }]
    documents = entries.reject { |entry| AUXILIARY_EXTS.include?(File.extname(entry[:name]).downcase) }
    raise Error, "Pacote sem arquivos para leitura" if documents.empty?
    session[:files] = documents.each_with_index.map do |entry, index|
      extension = File.extname(entry[:name]).downcase
      extension = sniff(entry[:body], "") if extension.empty?
      file = "arquivo-#{index}#{extension}"
      File.binwrite(File.join(session[:dir], file), entry[:body])
      companion = entries.find { |item| item[:name].downcase == entry[:name].sub(/\.[^.]+\z/, ".exp").downcase }
      values = companion ? vars.merge(exp_vars(companion[:body], utf8: companion[:body].dup.force_encoding("UTF-8").valid_encoding?)) : vars
      { name: entry[:name], file: file, ext: extension, label: extension.delete(".").upcase,
        size: entry[:body].bytesize, vars: values.reject { |key, _| key != key.upcase } }
    end
    # Pacote de um só documento: o .zip é só a embalagem do Suite, mostra o documento.
    if ext == ".zip" && documents.size == 1 && session[:title] == name
      session[:title] = single_document_title(session[:files][0], entries)
    end
    session[:file] = session[:files][0][:file]
    session[:name] = session[:files][0][:name]
    session[:info] = { title: session[:title], flags: flags, created: Time.now.iso8601 }
    session[:files].each do |item|
      next unless convert && OfficeConvert.target_ext(item[:ext])
      next if OfficeConvert::WORD_EXTS.include?(item[:ext]) && item[:ext] != ".doc" && !OfficeConvert.available?("Word")
      app = OfficeConvert::WORD_EXTS.include?(item[:ext]) ? "Word" : "Excel"
      item[:pending] = "Preparando #{item[:name]} com o #{app}..."
    end
    write_info(session)
    yield session if block_given?
    info_lock = Mutex.new
    # Word e Excel são independentes; uma planilha não segura todos os documentos
    # do pacote. Cada instância do Office continua atendendo apenas um arquivo por vez.
    groups = session[:files].select { |item| item[:pending] }.group_by { |item| OfficeConvert::WORD_EXTS.include?(item[:ext]) }
    groups.values.map do |items|
      Thread.new do
        items.each do |item|
          break if session[:cleaned]
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          begin
            converted = OfficeConvert.convert(File.join(session[:dir], item[:file]), vars: item[:vars], password: password)
            info_lock.synchronize do
              item[:render_file] = File.basename(converted)
              item[:render_ext] = File.extname(converted)
            end
            log.call("LEITOR", "#{item[:label]} convertido para #{item[:render_ext]}")
          rescue StandardError => e
            info_lock.synchronize { item[:note] = e.message }
            log.call("LEITOR", "não converteu #{item[:label]}: #{e.message}")
          ensure
            elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
            log.call("PERF", "preparo #{item[:label]}: #{(elapsed * 1000).round} ms")
            info_lock.synchronize do
              item.delete(:pending)
              write_info(session) unless session[:cleaned]
            end
          end
        end
      end
    end.each(&:value)
    log.call("LEITOR", "pronto: #{session[:title]} (#{session[:files].size} arquivo(s))")
    session
  end

  def document_title(vars, param = nil)
    doc_id = vars["IDDOCUMENT"] || vars["CDDOCUMENT"] || (param if param.to_s.strip.match?(/\A[\w.\/-]+\z/))
    return unless doc_id
    rev = vars["NMREVISION"] || vars["NRREVISION"]
    title = vars["NMTITLE"] || vars["NMDOCUMENT"]
    label = "#{doc_id}#{rev ? " (Rev. #{rev})" : ''}"
    title ? "#{label} - #{title}" : "Documento #{label}"
  end

  # Identificação do .exp do pacote; sem ela, o nome do arquivo, se não for só um código do Suite.
  def single_document_title(item, entries)
    exps = entries.select { |entry| File.extname(entry[:name]).downcase == ".exp" }
    vars = item[:vars]
    vars = exp_vars(exps[0][:body], utf8: exps[0][:body].dup.force_encoding("UTF-8").valid_encoding?) if vars.empty? && exps.size == 1
    name = item[:name].tr("\\", "/").split("/").last
    coded = name.match?(/\A\h{8}(?:-\h{4}){3}-\h{12}\w*\.\w+\z/)
    document_title(vars) || vars["NMTITLE"] || (coded ? "Documento #{item[:label]}" : name)
  end

  def write_info(session)
    first = session[:files].first
    data = session[:info].merge(first).merge(file: first[:render_file] || first[:file],
      ext: first[:render_ext] || first[:ext], files: session[:files])
    path = File.join(session[:dir], "info.json")
    File.write("#{path}.tmp", JSON.generate(data), encoding: "UTF-8")
    File.rename("#{path}.tmp", path)
  end

  def selected_file(session)
    session[:files] ? session[:files].fetch(session[:selected] || 0) : session
  end

  def prepare_package(path, name:, log:, ext: ".zip")
    body = File.binread(path)
    id = SecureRandom.hex(8)
    dir = File.join(ROOT, id)
    FileUtils.mkdir_p(dir)
    session = { id: id, dir: dir, ext: ext, title: name, size: body.bytesize,
                download_allowed: true, selected: 0, local_package: true }
    populate(session, body, name: name, ext: ext, log: log) { |early| yield early if block_given? }
  rescue StandardError
    FileUtils.rm_rf(dir) if dir
    raise
  end

  # Ao fechar o leitor: checkin (como o visualizador oficial ao fechar sem alterar) + limpeza
  def cleanup(session, log:)
    return if session.nil? || session[:cleaned]
    session[:cleaned] = true
    Thread.new do
      fetch = session[:fetch] || method(:http_get)
      if session[:checkin]
        url = "#{session[:checkin]}#{session[:checkin].include?('?') ? '&' : '?'}" \
              "nrsize=#{session[:size]}&nmfilehash=#{session[:sha1]}"
        begin
          res = fetch.call(url, cookie: session[:cookie_for].call(url))
          log.call("LEITOR", "checkin feito (#{res.code}) — #{session[:title]}")
        rescue StandardError => e
          log.call("LEITOR", "aviso: checkin falhou: #{e.message}")
        end
      end
      if session[:temp_cleaner]
        begin
          fetch.call(session[:temp_cleaner], cookie: session[:cookie_for].call(session[:temp_cleaner]))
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
