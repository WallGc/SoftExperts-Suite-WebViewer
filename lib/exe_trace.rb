# Rastreio dos lançadores .exe do SoftExpert (urigeneric), ligado com `ruby app.rb --trace-exe`.
#
# Objetivo: entender o que o .exe faz para achar outra forma de abrir o documento.
# Para cada .exe baixado, registra no log (categoria EXE-*):
#   - URL, tipo, Content-Disposition, tamanho, SHA-256, assinatura e versão do arquivo
#   - cópia do .exe em logs/urigeneric/ (para análise depois)
#   - o link .jnlp escondido no nome "URIRegister-<base64>$.exe"
#   - o .jnlp baixado com a sessão do app e os <argument> decodificados (base64)
#   - textos interessantes dentro do binário (URLs, jnlp, protocolos) e dados após o fim do PE
#   - os processos que o .exe abre (linha de comando completa), por 90 s
# Valores de token/cookie/senha aparecem mascarados no log; os arquivos copiados ficam inteiros.

require "digest"
require "digest/sha2" # explícito: o OCRAN só empacota o que é carregado ao iniciar
require "fileutils"
require "json"
require "net/http"
require "openssl"
require "uri"
begin
  require "win32/registry"
rescue LoadError
  nil
end

module ExeTrace
  KEYWORDS = /https?:|\.jnlp|jnlp|seged|softexpert|urigeneric|sesuite|javaws|java\.exe|\.php|cmd\.exe|powershell/i
  SECRET_KEYS = /token|cookie|senha|password|passwd|auth|session|route|(?<![a-z])sid/i
  WATCH_SECONDS = 90

  module_function

  # ------------------------------------------------------------------ helpers

  def b64(str)
    s = str.to_s.strip.tr("-_", "+/")
    s += "=" * ((4 - s.size % 4) % 4)
    out = s.unpack1("m")
    out.force_encoding("UTF-8")
    out.valid_encoding? ? out : out.force_encoding("ISO-8859-1").encode("UTF-8")
  rescue ArgumentError
    nil
  end

  def mask(text)
    text.to_s.gsub(/(-?[\w.-]*(?:#{SECRET_KEYS.source})[\w.-]*\s*[=:]\s*)("?)([^"\s;&]+)/i) do
      val = Regexp.last_match(3)
      "#{Regexp.last_match(1)}#{Regexp.last_match(2)}#{val[0, 6]}…(#{val.size})"
    end
  end

  def normalize_jnlp(raw)
    url = raw.strip
    url = "https://#{url.sub(%r{\A/+}, '')}" unless url.match?(%r{\Ahttps?://}i)
    url += ".jnlp" unless url.downcase.end_with?(".jnlp") || url.downcase.include?(".jnlp?")
    url
  end

  # Link .jnlp a partir do nome "URIRegister-<base64>$.exe" ou de "urigeneric:<base64>"
  def jnlp_from(text)
    t = text.to_s
    m = t.match(/\A(?:sesuite-file-net|urigeneric|seged|softexpert):(?:\/\/)?([A-Za-z0-9+\/=_-]{8,})/i) ||
        t.match(/URIRegister-([A-Za-z0-9+\/=_-]+)\$/i) ||
        t.match(/URIRegister-([A-Za-z0-9+\/=_-]{16,})/i)
    return nil unless m
    decoded = b64(m[1].sub(/\$+\z/, ""))
    decoded && (decoded.include?("/") || decoded.include?(".jnlp")) ? normalize_jnlp(decoded) : nil
  end

  # ------------------------------------------------------------------ análise do arquivo

  # info: { url:, mime:, disposition:, total: }  |  cookies: ->(url) { "a=b; c=d" }
  def analyze(path, log:, keep_dir:, info: {}, cookies: nil)
    Thread.new do
      Thread.current.report_on_exception = false
      begin
        analyze_now(path, log: log, keep_dir: keep_dir, info: info, cookies: cookies)
      rescue StandardError => e
        log.call("EXE-ERRO", "análise falhou: #{e.class}: #{e.message}")
      end
    end
  end

  def analyze_now(path, log:, keep_dir:, info: {}, cookies: nil)
    data = File.binread(path)
    name = File.basename(path)
    log.call("EXE", "arquivo: #{name} | #{data.bytesize} bytes | sha256 #{Digest::SHA256.hexdigest(data)}")
    log.call("EXE", "origem: #{info[:url]}") if info[:url]
    log.call("EXE", "tipo: #{info[:mime]} | disposition: #{info[:disposition]} | tamanho anunciado: #{info[:total]}") if info[:mime]

    FileUtils.mkdir_p(keep_dir)
    copy = File.join(keep_dir, "#{Time.now.strftime('%Y%m%d-%H%M%S')}_#{name}")
    FileUtils.cp(path, copy)
    log.call("EXE", "cópia guardada: #{copy}")

    file_details(path, log)

    jnlp = jnlp_from(name) || jnlp_from(info[:url].to_s) || jnlp_from(data.b.force_encoding("ISO-8859-1"))
    log.call("EXE-JNLP", jnlp ? "link .jnlp decodificado: #{jnlp}" : "nenhum link .jnlp no nome/URL/binário")

    interesting_strings(data).each { |s| log.call("EXE-TXT", mask(s)) }
    overlay(data, log, copy)

    fetch_jnlp(jnlp, log: log, keep_dir: keep_dir, cookies: cookies) if jnlp
    jnlp
  end

  def file_details(path, log)
    ps = <<~PS
      $p = $env:SESUITE_TRACE_FILE
      $s = Get-AuthenticodeSignature -LiteralPath $p
      $v = (Get-Item -LiteralPath $p).VersionInfo
      [pscustomobject]@{ assinatura = "$($s.Status)"; assinante = "$($s.SignerCertificate.Subject)";
        produto = $v.ProductName; versao = $v.FileVersion; descricao = $v.FileDescription;
        empresa = $v.CompanyName; original = $v.OriginalFilename } | ConvertTo-Json -Compress
    PS
    out = IO.popen({ "SESUITE_TRACE_FILE" => path },
                   ["powershell", "-NoProfile", "-NonInteractive", "-Command", ps], err: File::NULL, &:read)
    det = JSON.parse(out.to_s.strip) rescue nil
    return unless det
    log.call("EXE", "assinatura: #{det['assinatura']} #{det['assinante']}")
    log.call("EXE", "versão: #{det['produto']} #{det['versao']} | #{det['descricao']} | #{det['empresa']} | #{det['original']}")
  rescue StandardError
    nil
  end

  # Textos ASCII e UTF-16 do binário que parecem URLs/comandos/protocolos
  def interesting_strings(data, limit: 80)
    bin = data.b
    ascii = bin.scan(/[\x20-\x7e]{6,}/n)
    wide = bin.scan(/(?:[\x20-\x7e]\x00){6,}/n).map { |s| s.delete("\x00") }
    (ascii + wide).map { |s| s.force_encoding("UTF-8").strip }.select { |s| s.match?(KEYWORDS) }.uniq.first(limit)
  end

  # Dados depois do fim das seções do PE (instaladores costumam guardar a carga ali)
  def overlay(data, log, copy)
    bin = data.b
    return log.call("EXE", "não é um executável PE válido") unless bin.start_with?("MZ") && bin.bytesize > 0x40
    pe = bin[0x3c, 4].unpack1("L<")
    return log.call("EXE", "não é um PE válido (sem PE\\0\\0)") unless bin[pe, 4] == "PE\0\0"
    sections = bin[pe + 6, 2].unpack1("S<")
    opt_size = bin[pe + 20, 2].unpack1("S<")
    magic = bin[pe + 24, 2].unpack1("S<")
    table = pe + 24 + opt_size
    ends = (0...sections).map do |i|
      raw_size, raw_ptr = bin[table + i * 40 + 16, 8].unpack("L<L<")
      raw_ptr + raw_size
    end
    pe_end = ends.max.to_i
    sec_dir = pe + 24 + (magic == 0x20b ? 144 : 128) # diretório 4 = certificado (Authenticode)
    cert_off, cert_size = bin[sec_dir, 8].to_s.unpack("L<L<")
    extra = bin.bytesize - pe_end
    extra -= cert_size.to_i if cert_off.to_i >= pe_end && cert_size.to_i.positive?
    log.call("EXE", "PE #{magic == 0x20b ? '64' : '32'} bits, #{sections} seções, fim em #{pe_end}, " \
                    "assinatura #{cert_size.to_i} bytes, dados extras: #{[extra, 0].max} bytes")
    return unless extra > 16
    blob = bin[pe_end, extra]
    kind = { "PK" => "zip", "7z" => "7z", "\x1f\x8b".b => "gzip", "<?" => "xml", "{\"" => "json" }
           .find { |sig, _| blob.start_with?(sig) }&.last || "desconhecido"
    out = "#{copy}.extra.bin"
    File.binwrite(out, blob)
    log.call("EXE", "dados extras (#{kind}) salvos em #{out}: #{mask(blob[0, 200].gsub(/[^\x20-\x7e]/n, '.'))}")
  rescue StandardError => e
    log.call("EXE-ERRO", "leitura do PE falhou: #{e.message}")
  end

  # ------------------------------------------------------------------ .jnlp

  def fetch_jnlp(url, log:, keep_dir:, cookies: nil)
    uri = URI(url)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = uri.scheme == "https"
    http.verify_mode = OpenSSL::SSL::VERIFY_NONE # certificados internos, igual ao navegador do app
    http.open_timeout = http.read_timeout = 15
    req = Net::HTTP::Get.new(uri)
    cookie = cookies&.call(url).to_s
    req["Cookie"] = cookie unless cookie.empty?
    res = http.request(req)
    log.call("EXE-JNLP", "GET #{url} -> #{res.code} #{res['content-type']} #{res.body.to_s.bytesize} bytes " \
                         "(#{cookie.empty? ? 'sem' : 'com'} cookies da sessão)")
    return unless res.is_a?(Net::HTTPSuccess)
    xml = res.body.to_s
    file = File.join(keep_dir, "#{Time.now.strftime('%Y%m%d-%H%M%S')}_#{File.basename(uri.path)}")
    File.write(file, xml)
    log.call("EXE-JNLP", "salvo em #{file}")
    parse_jnlp(xml).each { |line| log.call("EXE-JNLP", mask(line)) }
  rescue StandardError => e
    log.call("EXE-ERRO", "download do .jnlp falhou: #{e.class}: #{e.message}")
  end

  def parse_jnlp(xml)
    lines = []
    lines << "codebase: #{xml[/codebase\s*=\s*"([^"]*)"/i, 1]}" if xml.match?(/codebase\s*=/i)
    lines << "main-class: #{xml[/main-class\s*=\s*"([^"]*)"/i, 1]}" if xml.match?(/main-class\s*=/i)
    xml.scan(/<jar[^>]*href\s*=\s*"([^"]*)"/i).flatten.each { |j| lines << "jar: #{j}" }
    xml.scan(/<property[^>]*name\s*=\s*"([^"]*)"[^>]*value\s*=\s*"([^"]*)"/i).each { |n, v| lines << "property: #{n}=#{v}" }
    xml.scan(%r{<argument>\s*([^<]+?)\s*</argument>}i).flatten.each_with_index do |arg, i|
      dec = b64(arg)
      readable = dec && dec.scrub.count("^ -~\u00a0-\u00ff").zero?
      lines << "argumento #{i + 1}: #{readable ? dec : arg}"
    end
    lines
  end

  # ------------------------------------------------------------------ processos abertos pelo .exe

  # Acompanha o processo `pid` (ou qualquer um rodando `path`) e todos os filhos por WATCH_SECONDS,
  # registrando cada processo novo com a linha de comando e quando ele termina.
  def watch(path:, log:, pid: nil, seconds: WATCH_SECONDS)
    ps = <<~'PS'
      $root = [int]$env:SESUITE_TRACE_PID; $exe = $env:SESUITE_TRACE_FILE
      $deadline = (Get-Date).AddSeconds([int]$env:SESUITE_TRACE_SECONDS)
      $tracked = @{}
      while ((Get-Date) -lt $deadline) {
        $all = Get-CimInstance Win32_Process -Property ProcessId,ParentProcessId,Name,CommandLine,ExecutablePath
        foreach ($p in $all) {
          if ($tracked.ContainsKey([int]$p.ProcessId)) { continue }
          $isRoot = ($p.ProcessId -eq $root) -or ($exe -and $p.ExecutablePath -eq $exe)
          if ($isRoot -or $tracked.ContainsKey([int]$p.ParentProcessId)) {
            $tracked[[int]$p.ProcessId] = $true
            [pscustomobject]@{ ev = 'novo'; pid = $p.ProcessId; pai = $p.ParentProcessId; nome = $p.Name;
              caminho = $p.ExecutablePath; cmd = $p.CommandLine } | ConvertTo-Json -Compress
          }
        }
        $alive = @{}; foreach ($p in $all) { $alive[[int]$p.ProcessId] = $true }
        foreach ($id in @($tracked.Keys)) {
          if ($tracked[$id] -and -not $alive.ContainsKey($id)) {
            $tracked[$id] = $false
            [pscustomobject]@{ ev = 'fim'; pid = $id } | ConvertTo-Json -Compress
          }
        }
        Start-Sleep -Milliseconds 400
      }
    PS
    env = { "SESUITE_TRACE_PID" => pid.to_i.to_s, "SESUITE_TRACE_FILE" => path.tr("/", "\\"),
            "SESUITE_TRACE_SECONDS" => seconds.to_s }
    log.call("EXE-PROC", "acompanhando processos do .exe por #{seconds}s#{pid ? " (pid #{pid})" : ''}")
    Thread.new do
      Thread.current.report_on_exception = false
      IO.popen(env, ["powershell", "-NoProfile", "-NonInteractive", "-Command", ps], err: File::NULL) do |io|
        io.each_line do |l|
          ev = JSON.parse(l) rescue next
          if ev["ev"] == "novo"
            log.call("EXE-PROC", "novo processo #{ev['pid']} (pai #{ev['pai']}) #{ev['nome']}: #{mask(ev['cmd'] || ev['caminho'])}")
          else
            log.call("EXE-PROC", "processo #{ev['pid']} terminou")
          end
        end
      end
      log.call("EXE-PROC", "fim do acompanhamento")
    rescue StandardError => e
      log.call("EXE-ERRO", "acompanhamento de processos falhou: #{e.message}")
    end
  end

  # Comando registrado no Windows para um protocolo (ex.: urigeneric -> "C:\...\x.exe" "%1")
  def protocol_handler(scheme)
    require "win32/registry"
    Win32::Registry::HKEY_CLASSES_ROOT.open("#{scheme}\\shell\\open\\command") { |k| k.read("")[1] }
  rescue StandardError, LoadError
    nil
  end
end
