# Logger via Chrome DevTools Protocol (CDP).
#
# O WebView2 é iniciado com --remote-debugging-port; este módulo conecta no
# endpoint do *browser*, faz auto-attach em TODOS os alvos (janela principal,
# popups, iframes de outro processo, workers) com waitForDebuggerOnStart — assim
# nada do início de um popup se perde — e registra navegação, requisições,
# respostas, falhas, console, erros JS, downloads, diálogos e os eventos do
# hook.js (cliques, window.open, submits).
#
# Saída: logs/sessao-AAAAMMDD-HHMMSS.log   (legível)
#        logs/sessao-AAAAMMDD-HHMMSS.jsonl (bruto, 1 evento CDP por linha)

require "json"
require "net/http"
require "time"
require_relative "ws_client"

class LogWriter
  # console: imprime no stdout (config "Debug") | files: grava .log/.jsonl (config "Log")
  def initialize(dir, console: true, files: true)
    @console = console
    @files = files
    @lock = Mutex.new
    return unless files
    Dir.mkdir(dir) unless Dir.exist?(dir)
    stamp = Time.now.strftime("%Y%m%d-%H%M%S")
    @text_path = File.join(dir, "sessao-#{stamp}.log")
    @json_path = File.join(dir, "sessao-#{stamp}.jsonl")
    @text = File.open(@text_path, "w:UTF-8")
    @json = File.open(@json_path, "w:UTF-8")
    @text.sync = true
    @json.sync = true
  end

  attr_reader :text_path, :json_path

  def line(cat, who, msg)
    # data: URLs (ex.: a barra de abas) podem ter dezenas de KB — encurta no log legível
    msg = msg.to_s.gsub(/data:[^\s]{120,}/) { |m| "#{m[0, 40]}…(#{m.size} chars)" }
    ts = Time.now.strftime("%H:%M:%S.%L")
    out = format("[%s] [%-8s] %-4s | %s", ts, cat, who, msg)
    @lock.synchronize do
      @text&.puts(out) unless @text&.closed?
      ($stdout.puts(out) rescue nil) if @console
    end
  end

  def detail(msg)
    @lock.synchronize { @text.puts("#{' ' * 34}#{msg}") if @text && !@text.closed? }
  end

  def json(record)
    return unless @json
    record = { t: Time.now.iso8601(3) }.merge(record)
    @lock.synchronize { @json.puts(JSON.generate(record)) unless @json.closed? }
  rescue StandardError => e
    @lock.synchronize { @json.puts(JSON.generate(t: Time.now.iso8601(3), erro_serializacao: e.message)) unless @json.closed? }
  end

  def close
    @lock.synchronize do
      @text.close if @text && !@text.closed?
      @json.close if @json && !@json.closed?
    end
  end
end

class CdpLogger
  attr_accessor :request_observer
  STATIC_TYPES = %w[Image Stylesheet Font Media Manifest].freeze
  CUSTOM_SCHEME = /\A(urigeneric|seged|softexpert|sesuite-[\w-]+):/i
  SECRET_RE = /((?:\A|[&?"'\s{,])[^=&"'\s{,]*(?:pass|senha|pwd|secret)[^=&"'\s]*["']?\s*[=:]\s*["']?)([^&"'\s,}]*)/i
  JSON_SKIP = %w[Network.dataReceived Network.requestWillBeSentExtraInfo Network.responseReceivedExtraInfo
                 Network.resourceChangedPriority Page.lifecycleEvent].freeze

  # static_in_text: registra imagens/css/fontes também no .log legível (no .jsonl sempre vão)
  def initialize(port:, log:, hook_js:, static_in_text: false, on_ready: nil)
    @port = port
    @log = log
    @hook_js = hook_js
    @static_in_text = static_in_text
    @on_ready = on_ready
    @ready_fired = false
    @next_id = 0
    @pending = {}       # id => [sessionId, method]
    @targets = {}       # targetId => { label:, type:, url:, opener: }
    @sessions = {}      # sessionId => targetId
    @frames = {}        # frameId => url
    @contexts = {}      # [sessionId, contextId] => frameId
    @requests = {}      # [sessionId, requestId] => { url:, type:, method:, ts: }
    @label_seq = 0
    @lock = Mutex.new       # protege @waiters
    @send_lock = Mutex.new  # protege @next_id/@pending (envio de várias threads)
    @waiters = {}           # id => Queue (chamadas síncronas via #call)
  end

  # O auto-attach usa waitForDebuggerOnStart: cada página nova fica PAUSADA até o logger mandar
  # seguir. Se o logger morresse com a conexão aberta, as páginas novas ficariam congeladas
  # ("Depurador pausado em outra guia"). Por isso: qualquer falha fecha o socket (o navegador
  # solta as páginas pausadas) e o logger reconecta sozinho.
  MAX_RECONNECTS = 30

  def start
    @thread = Thread.new do
      Thread.current.report_on_exception = false
      failures = 0
      until @stopping
        begin
          run
        rescue WsClient::Closed, IOError, SystemCallError => e
          break if @stopping
          @log.line("CDP", "--", "conexão DevTools caiu (#{e.message}) — reconectando")
        rescue StandardError => e
          break if @stopping
          @log.line("CDP", "--", "falha no logger: #{e.class}: #{e.message} — reconectando")
          @log.detail(e.backtrace.first(5).join(" <- ")) if e.backtrace
        ensure
          fire_ready # nunca deixa a janela esperando
          (@ws&.close rescue nil)
        end
        break if @stopping || (failures += 1) > MAX_RECONNECTS
        sleep 1
        reset_sessions
      end
    end
    self
  end

  def stop
    @stopping = true
    @ws&.close
    @thread&.join(2)
  end

  # Segundo plano: o WebView2 foi descarregado. Desliga a conexão sem tentar reconectar
  # (os cookies já foram copiados por #snapshot_cookies com o navegador ainda aberto).
  # Não espera a thread: ela pode estar aguardando a porta DevTools ou um reconectar.
  def pause
    @offline_mode = true
    @stopping = true
    (@ws&.close rescue nil)
    @thread&.kill
    @ws = nil
  end

  # Interface reaberta: reconecta ao novo processo do navegador e avisa on_ready de novo.
  def resume
    @restoring_cookies = true
    @offline_mode = false
    @stopping = false
    @ready_fired = false
    reset_sessions
    start
  end

  # Cópia em memória dos cookies, usada enquanto o navegador não está aberto.
  def snapshot_cookies
    cookies = read_cookies
    cookie_lock.synchronize { @offline_cookies = cookies } if cookies.is_a?(Array)
  rescue StandardError
    nil
  end

  # A cópia fica apenas em RAM e mantém a validade original. Recriar o WebView2 apaga
  # cookies de sessão; devolve-os antes de liberar a navegação da primeira aba.
  def restore_cookies
    return true unless @restoring_cookies
    cookie_lock.synchronize do
      cookies = Array(@offline_cookies).reject { |c| c["expires"].to_f.positive? && c["expires"].to_f <= Time.now.to_f }
      params = cookies.map { |c| cookie_params(c) } + Array(@offline_changes)
      response = params.empty? ? { "result" => {} } : call("Storage.setCookies", { cookies: params })
      return false unless response && !response["error"]
      @restoring_cookies = false
      @offline_changes = nil
      @offline_cookies = nil
    end
    true
  end

  # A extensão e o motor usam o mesmo estado mesmo sem processos do navegador.
  def read_cookies
    cookie_lock.synchronize do
      return @offline_cookies&.map(&:dup) if @offline_mode || @restoring_cookies
    end
    call("Storage.getCookies")&.dig("result", "cookies")
  end

  def set_cookie_params(params)
    cookie_lock.synchronize do
      if @offline_mode || @restoring_cookies
        return nil unless @offline_cookies
        params.each do |param|
          c = param.transform_keys(&:to_s)
          uri = URI(c["url"]) if c["url"]
          c["domain"] ||= uri&.host
          c["path"] ||= "/"
          key = ->(item) { item.values_at("name", "domain", "path") }
          @offline_cookies.reject! { |old| key.call(old) == key.call(c) }
          unless c["expires"].to_f.positive? && c["expires"].to_f <= Time.now.to_f
            c["session"] = !c.key?("expires")
            @offline_cookies << c.reject { |k, _| k == "url" }
          end
        end
        (@offline_changes ||= []).concat(params)
        return { "result" => {} }
      end
    end
    call("Storage.setCookies", { cookies: params })
  end

  # para testes: derruba a conexão como se ela tivesse corrompido
  def simulate_failure! = (@ws&.instance_variable_get(:@sock)&.close rescue nil)

  # Chamada síncrona a um método CDP do browser (de qualquer thread, exceto a do logger).
  def call(method, params = {}, timeout: 3)
    return nil unless @ws
    q = Queue.new
    id = nil
    @lock.synchronize do
      id = send_cmd(nil, method, params)
      @waiters[id] = q
    end
    q.pop(timeout: timeout)
  ensure
    @lock.synchronize { @waiters.delete(id) } if id
  end

  # Igual ao app Node: converte cookies de sessão em persistentes (1 ano) antes de sair,
  # para o login sobreviver ao reinício do app.
  def persist_session_cookies(except_hosts: [])
    res = call("Storage.getCookies") or return 0
    cookies = Array(res.dig("result", "cookies")).select do |c|
      c["session"] && !except_hosts.include?(c["domain"].to_s.delete_prefix(".").downcase)
    end
    return 0 if cookies.empty?
    expires = Time.now.to_i + 365 * 24 * 3600
    params = cookies.map do |c|
      { name: c["name"], value: c["value"], domain: c["domain"], path: c["path"] || "/", secure: c["secure"],
        httpOnly: c["httpOnly"], expires: expires }.tap { |h| h[:sameSite] = c["sameSite"] if c["sameSite"] }
    end
    call("Storage.setCookies", { cookies: params })
    @log.line("COOKIE", "--", "#{cookies.size} cookies de sessão salvos como persistentes")
    cookies.size
  end

  # Cabeçalho Cookie da sessão do app para `url` (usado pelo rastreio do .exe para baixar o .jnlp)
  def cookie_header(url)
    host = URI(url).host.to_s.downcase
    cookies = cookie_list or return ""
    cookies.select do |c|
      d = c["domain"].to_s.downcase.delete_prefix(".")
      host == d || host.end_with?(".#{d}")
    end.map { |c| "#{c['name']}=#{c['value']}" }.join("; ")
  rescue StandardError
    ""
  end

  # Session source for the background engine. nil means CDP unavailable; an empty
  # string means the browser positively reported no cookies for this login URL.
  def session_cookie_header(url)
    uri = URI(url)
    cookies = cookie_list
    return nil unless cookies.is_a?(Array)
    now = Time.now.to_f
    cookies.select do |cookie|
      domain = cookie["domain"].to_s.downcase
      host = uri.host.to_s.downcase
      domain_ok = domain.start_with?(".") ? host == domain[1..] || host.end_with?(domain) : host == domain
      path = cookie["path"].to_s.empty? ? "/" : cookie["path"]
      request_path = uri.path.empty? ? "/" : uri.path
      path_ok = request_path == path || request_path.start_with?(path.end_with?("/") ? path : path + "/")
      expiry = cookie["expires"].to_f
      domain_ok && path_ok && !cookie["partitionKey"] && (!cookie["secure"] || uri.scheme == "https") && (expiry <= 0 || expiry > now)
    end.sort_by { |cookie| -cookie["path"].to_s.size }.map { |cookie| "#{cookie['name']}=#{cookie['value']}" }.join("; ")
  rescue StandardError
    nil
  end

  private

  def cookie_lock = (@cookie_lock ||= Mutex.new)

  def cookie_params(cookie)
    fields = %w[name value domain path secure httpOnly sameSite priority partitionKey sourceScheme sourcePort]
    cookie.slice(*fields).tap do |params|
      params["expires"] = cookie["expires"] if !cookie["session"] && cookie["expires"].to_f.positive?
    end
  end

  # Cookies do navegador; com ele fechado (segundo plano), a cópia feita em #pause.
  def cookie_list
    live = read_cookies
    live.is_a?(Array) ? live : @offline_cookies
  end

  # ------------------------------------------------------------------ conexão

  def run
    url = wait_for_browser_ws
    uri = URI(url)
    @ws = WsClient.new(uri.host, uri.port, uri.path)
    @log.line("CDP", "--", "conectado ao DevTools (porta #{@port})")

    send_cmd(nil, "Target.setDiscoverTargets", discover: true)
    send_cmd(nil, "Browser.setDownloadBehavior", behavior: "default", eventsEnabled: true)
    send_cmd(nil, "Target.setAutoAttach", autoAttach: true, waitForDebuggerOnStart: true, flatten: true)
    send_cmd(nil, "Target.getTargets")
    fire_ready # auto-attach ativo: a partir daqui nenhum alvo novo escapa do log

    loop do
      raw = @ws.read_message # erro de leitura sobe (reconecta); erro ao tratar um evento, não
      begin
        handle(JSON.parse(raw))
      rescue StandardError => e
        @log.line("CDP", "--", "evento ignorado (#{e.class}: #{e.message[0, 120]})")
      end
    end
  end

  # depois de reconectar, as sessões antigas não valem mais (os rótulos T1, T2... continuam)
  def reset_sessions
    @send_lock.synchronize { @pending.clear }
    @sessions.clear
    @contexts.clear
    @requests.clear
  end

  def wait_for_browser_ws
    deadline = Time.now + 30
    loop do
      begin
        body = Net::HTTP.get(URI("http://127.0.0.1:#{@port}/json/version"))
        return JSON.parse(body).fetch("webSocketDebuggerUrl")
      rescue StandardError
        raise "DevTools não respondeu na porta #{@port} em 30s" if Time.now > deadline
        sleep 0.15
      end
    end
  end

  def send_cmd(session_id, method, params = {})
    @send_lock.synchronize do
      id = (@next_id += 1)
      msg = { id: id, method: method, params: params }
      msg[:sessionId] = session_id if session_id
      @pending[id] = [session_id, method]
      @ws.send_text(JSON.generate(msg))
      id
    end
  end

  def fire_ready
    return if @ready_fired
    @ready_fired = true
    @on_ready&.call
  end

  # ------------------------------------------------------------------ despacho

  def handle(msg)
    if msg.key?("id")
      waiter = @lock.synchronize { @waiters[msg["id"]] }
      waiter&.push(msg)
      sid, method = @send_lock.synchronize { @pending.delete(msg["id"]) }
      if msg["error"] && msg["error"]["message"].to_s.include?("Session with given id not found")
        # página fechou antes de o logger terminar de ligar o monitoramento (painel aberto e fechado rápido)
        @log.json(cat: "CDP", target: who(sid), method: method, nota: "página já fechada", error: msg["error"])
      elsif msg["error"]
        @log.line("CDP-ERR", who(sid), "#{method}: #{msg['error']['message']}")
        @log.json(cat: "CDP-ERR", target: who(sid), method: method, error: msg["error"])
      elsif method == "Target.getTargets"
        attach_missing(msg.dig("result", "targetInfos") || [])
      end
      return
    end

    method = msg["method"]
    params = msg["params"] || {}
    sid = msg["sessionId"]
    unless JSON_SKIP.include?(method)
      @log.json(cat: "CDP", target: who(sid), session: sid, method: method, params: trim_params(method, params))
    end

    handler = EVENT_HANDLERS[method]
    send(handler, sid, params) if handler
  end

  EVENT_HANDLERS = {
    "Target.targetCreated" => :on_target_created,
    "Target.targetInfoChanged" => :on_target_info_changed,
    "Target.targetDestroyed" => :on_target_destroyed,
    "Target.attachedToTarget" => :on_attached,
    "Target.detachedFromTarget" => :on_detached,
    "Page.frameNavigated" => :on_frame_navigated,
    "Page.frameRequestedNavigation" => :on_frame_requested_navigation,
    "Page.navigatedWithinDocument" => :on_navigated_within_document,
    "Page.windowOpen" => :on_window_open,
    "Page.javascriptDialogOpening" => :on_dialog,
    "Page.loadEventFired" => :on_load,
    "Page.frameDetached" => :on_frame_detached,
    "Browser.downloadWillBegin" => :on_download_begin,
    "Browser.downloadProgress" => :on_download_progress,
    "Network.requestWillBeSent" => :on_request,
    "Network.responseReceived" => :on_response,
    "Network.loadingFinished" => :on_loading_finished,
    "Network.loadingFailed" => :on_loading_failed,
    "Network.webSocketCreated" => :on_websocket,
    "Runtime.executionContextCreated" => :on_context_created,
    "Runtime.consoleAPICalled" => :on_console,
    "Runtime.exceptionThrown" => :on_exception,
    "Log.entryAdded" => :on_log_entry
  }.freeze

  # ------------------------------------------------------------------ alvos

  def target_for(info)
    @targets[info["targetId"]] ||= begin
      @label_seq += 1
      { label: "T#{@label_seq}", type: info["type"], url: info["url"], opener: info["openerId"] }
    end
  end

  def who(sid)
    tid = sid && @sessions[sid]
    (tid && @targets[tid]&.dig(:label)) || "--"
  end

  def label_of(target_id)
    @targets[target_id]&.dig(:label) || target_id.to_s[0, 6]
  end

  def on_target_created(_sid, p)
    info = p["targetInfo"]
    t = target_for(info)
    opener = info["openerId"] ? " aberto por #{label_of(info['openerId'])}" : ""
    @log.line("TARGET", t[:label], "novo #{info['type']}#{opener} #{info['url']}")
  end

  # Neste runtime o frame principal nem sempre emite Page.frameNavigated; a troca de URL
  # do alvo (commit da navegação) é o sinal confiável — vale para page e popups ("other").
  def on_target_info_changed(_sid, p)
    info = p["targetInfo"]
    t = target_for(info)
    t[:url] = info["url"]
    log_main_nav(t, info["url"]) if %w[page other].include?(info["type"])
  end

  def log_main_nav(t, url, suffix = "")
    return if url.to_s.empty? || url == "about:blank" || url == t[:last_nav]
    t[:last_nav] = url
    @log.line("NAV", t[:label], "#{url}#{suffix}")
  end

  def on_target_destroyed(_sid, p)
    t = @targets[p["targetId"]]
    @log.line("TARGET", t ? t[:label] : "--", "fechado #{t && t[:type]} #{t && t[:url]}")
  end

  def attach_missing(infos)
    attached = @sessions.values
    infos.each do |info|
      next unless info["type"] == "page"
      next if attached.include?(info["targetId"])
      target_for(info)
      send_cmd(nil, "Target.attachToTarget", targetId: info["targetId"], flatten: true)
    end
  end

  def on_attached(parent_sid, p)
    info = p["targetInfo"]
    sid = p["sessionId"]
    tid = info["targetId"]
    t = target_for(info)

    if @sessions.value?(tid) # attach duplicado (auto-attach + getTargets): solta o segundo
      send_cmd(sid, "Runtime.runIfWaitingForDebugger") if p["waitingForDebugger"]
      send_cmd(parent_sid, "Target.detachFromTarget", sessionId: sid)
      return
    end
    @sessions[sid] = tid

    case info["type"]
    when "page", "iframe", "other" # "other" = popup hospedado pelo app (NewWindow do WebView2)
      send_cmd(sid, "Runtime.enable")
      send_cmd(sid, "Page.enable")
      send_cmd(sid, "Network.enable", maxPostDataSize: 65_536)
      send_cmd(sid, "Log.enable")
      send_cmd(sid, "Page.addScriptToEvaluateOnNewDocument", source: @hook_js, runImmediately: true)
      send_cmd(sid, "Target.setAutoAttach", autoAttach: true, waitForDebuggerOnStart: true, flatten: true)
    when "worker", "shared_worker", "service_worker"
      send_cmd(sid, "Runtime.enable")
      send_cmd(sid, "Network.enable")
    end
    send_cmd(sid, "Runtime.runIfWaitingForDebugger")
    @log.line("ATTACH", t[:label], "#{info['type']} monitorado #{info['url']}")
  end

  def on_detached(_sid, p)
    @sessions.delete(p["sessionId"])
  end

  # ------------------------------------------------------------------ navegação

  def frame_tag(sid, frame_id)
    return "" if frame_id.nil? || frame_id == @sessions[sid]
    url = @frames[frame_id]
    url ? "[iframe #{short(url, 60)}] " : "[iframe] "
  end

  def on_frame_navigated(sid, p)
    f = p["frame"]
    @frames[f["id"]] = f["url"] + f["urlFragment"].to_s
    name = f["name"].to_s.empty? ? "" : " (name=#{f['name']})"
    if f["parentId"]
      @log.line("FRAME", who(sid), "#{f['url']}#{f['urlFragment']}#{name} [#{f['mimeType']}]")
    elsif (t = @targets[@sessions[sid]])
      log_main_nav(t, f["url"] + f["urlFragment"].to_s)
    end
  end

  def on_frame_requested_navigation(sid, p)
    cat = p["url"].to_s.match?(CUSTOM_SCHEME) ? "PROTO" : "NAV-REQ"
    @log.line(cat, who(sid), "#{frame_tag(sid, p['frameId'])}#{p['reason']} -> #{p['url']} (disposition=#{p['disposition']})")
  end

  def on_navigated_within_document(sid, p)
    @log.line("NAV#", who(sid), "#{frame_tag(sid, p['frameId'])}#{p['url']}")
  end

  def on_window_open(sid, p)
    feats = Array(p["windowFeatures"]).join(",")
    @log.line("POPUP", who(sid), "window.open #{p['url']} name=#{p['windowName'].inspect} " \
                                 "features=#{feats.inspect} gesto=#{p['userGesture']}")
  end

  def on_dialog(sid, p)
    @log.line("DIALOG", who(sid), "#{p['type']}: #{short(p['message'], 500)}")
  end

  def on_load(sid, _p)
    @log.line("LOAD", who(sid), "load concluído")
  end

  def on_frame_detached(_sid, p)
    @frames.delete(p["frameId"])
  end

  # ------------------------------------------------------------------ downloads

  def on_download_begin(_sid, p)
    @log.line("DOWNLOAD", "--", "início #{p['suggestedFilename']} <- #{p['url']}")
  end

  def on_download_progress(_sid, p)
    return if p["state"] == "inProgress"
    @log.line("DOWNLOAD", "--", "#{p['state']} (#{p['receivedBytes']} bytes) guid=#{p['guid']}")
  end

  # ------------------------------------------------------------------ rede

  def static?(type)
    STATIC_TYPES.include?(type)
  end

  def on_request(sid, p)
    req = p["request"]
    begin
      @request_observer&.call(req)
    rescue StandardError
      nil # An optional background integration must not interrupt browser events.
    end
    key = [sid, p["requestId"]]

    if (redir = p["redirectResponse"])
      prev = @requests[key]
      @log.line("REDIR", who(sid), "#{redir['status']} #{prev ? prev[:url] : redir['url']} -> #{req['url']}")
    end

    @requests[key] = { url: req["url"], type: p["type"], method: req["method"], ts: p["timestamp"] }
    return if static?(p["type"]) && !@static_in_text

    cat = req["url"].match?(CUSTOM_SCHEME) ? "PROTO" : "REQ"
    init = p["initiator"] || {}
    origin = init["url"] || init.dig("stack", "callFrames", 0, "url")
    origin_txt = origin ? " (por #{init['type']} #{short(origin, 80)})" : " (por #{init['type']})"
    @log.line(cat, who(sid), "#{frame_tag(sid, p['frameId'])}#{req['method']} #{p['type']} #{req['url']}#{origin_txt}")

    if req["postData"]
      @log.detail("body: #{short(redact(req['postData']), 1500)}")
    elsif req["hasPostData"]
      @log.detail("body: (grande demais / binário — não capturado)")
    end
  end

  def on_response(sid, p)
    res = p["response"]
    r = @requests[[sid, p["requestId"]]]
    type = p["type"]
    status = res["status"].to_i
    return if static?(type) && !@static_in_text && status < 400

    ms = r && r[:ts] ? " #{((p['timestamp'] - r[:ts]) * 1000).round} ms" : ""
    headers = res["headers"] || {}
    extra = []
    %w[content-disposition location].each do |h|
      v = headers.find { |k, _| k.casecmp?(h) }&.last
      extra << "#{h}=#{v}" if v
    end
    cache = res["fromDiskCache"] ? " (cache)" : ""
    @log.line("RES", who(sid), "#{status} #{res['mimeType']}#{ms}#{cache} #{res['url']}" +
                               (extra.empty? ? "" : "  [#{extra.join('; ')}]"))
  end

  def on_loading_finished(sid, p)
    @requests.delete([sid, p["requestId"]])
  end

  def on_loading_failed(sid, p)
    r = @requests.delete([sid, p["requestId"]])
    reason = [p["errorText"], p["blockedReason"], p["corsErrorStatus"]&.dig("corsError"),
              (p["canceled"] ? "cancelado" : nil)].compact.join(" / ")
    @log.line("FAIL", who(sid), "#{reason} #{r ? "#{r[:method]} #{r[:type]} #{r[:url]}" : p['requestId']}")
  end

  def on_websocket(sid, p)
    @log.line("WS", who(sid), p["url"])
  end

  # ------------------------------------------------------------------ JS

  def on_context_created(sid, p)
    ctx = p["context"]
    @contexts[[sid, ctx["id"]]] = ctx.dig("auxData", "frameId")
  end

  def on_console(sid, p)
    args = p["args"] || []
    first = args.first
    frame_id = @contexts[[sid, p["executionContextId"]]]

    if first && first["type"] == "string" && first["value"].to_s.start_with?("__HLOG__")
      on_hook(sid, frame_id, first["value"].delete_prefix("__HLOG__"))
      return
    end

    text = args.map { |a| arg_text(a) }.join(" ")
    loc = p.dig("stackTrace", "callFrames", 0)
    where = loc ? "  @ #{short(loc['url'], 80)}:#{loc['lineNumber'].to_i + 1}" : ""
    @log.line("CONSOLE", who(sid), "#{frame_tag(sid, frame_id)}#{p['type']}: #{short(text, 2000)}#{where}")
  end

  def on_hook(sid, frame_id, json)
    data = JSON.parse(json)
    type = data.delete("type")
    @log.json(cat: "HOOK", target: who(sid), frame: @frames[frame_id], type: type, data: data)
    tag = frame_tag(sid, frame_id)

    case type
    when "click", "dblclick", "click.custom-scheme"
      el = data["el"] || {}
      parts = ["<#{el['tag']}"]
      parts << "##{el['id']}" if el["id"]
      parts << " name=#{el['name']}" if el["name"]
      parts << ">"
      parts << " \"#{el['text']}\"" if el["text"]
      parts << " href=#{el['href']}" if el["href"]
      parts << " target=#{el['target']}" if el["target"]
      cat = type == "click.custom-scheme" ? "PROTO" : type.upcase
      @log.line(cat, who(sid), "#{tag}#{parts.join}")
      @log.detail("onclick: #{el['onclick']}") if el["onclick"]
    when "window.open"
      blocked = data["blocked"] ? "  ** BLOQUEADO **" : ""
      @log.line("JS-OPEN", who(sid), "#{tag}window.open(#{data['url'].inspect}, #{data['name'].inspect}, " \
                                     "#{data['features'].inspect})#{blocked}")
    when "form.submit", "form.submit()"
      @log.line("SUBMIT", who(sid), "#{tag}#{data['method']} #{data['action']} target=#{data['target'].inspect} " \
                                    "form=#{data['id'] || data['name']}#{type == 'form.submit()' ? ' (via script)' : ''}")
    when "window.close"
      @log.line("JS-CLOSE", who(sid), "#{tag}window.close()")
    when "beforeunload"
      @log.line("UNLOAD", who(sid), "#{tag}saindo da página")
    else
      @log.line("HOOK", who(sid), "#{tag}#{type} #{short(JSON.generate(data), 300)}")
    end
  rescue JSON::ParserError
    @log.line("HOOK", who(sid), "mensagem inválida: #{short(json, 200)}")
  end

  def on_exception(sid, p)
    d = p["exceptionDetails"] || {}
    desc = d.dig("exception", "description") || d["text"]
    where = d["url"] ? "  @ #{short(d['url'], 80)}:#{d['lineNumber'].to_i + 1}" : ""
    @log.line("JS-ERR", who(sid), "#{short(desc, 1500)}#{where}")
  end

  def on_log_entry(sid, p)
    e = p["entry"] || {}
    url = e["url"] ? "  @ #{short(e['url'], 100)}" : ""
    @log.line("BROWSER", who(sid), "#{e['level']}/#{e['source']}: #{short(e['text'], 1000)}#{url}")
  end

  # ------------------------------------------------------------------ util

  def arg_text(a)
    return a["value"].to_s if a.key?("value")
    return a["unserializableValue"] if a.key?("unserializableValue")
    if (prev = a["preview"]) && prev["properties"]
      props = prev["properties"].first(8).map { |pr| "#{pr['name']}: #{pr['value']}" }.join(", ")
      return "#{a['className'] || a['subtype'] || a['type']} {#{props}#{prev['overflow'] ? ', …' : ''}}"
    end
    a["description"] || a["type"]
  end

  def redact(str)
    str.to_s.gsub(SECRET_RE, '\1***')
  end

  def short(s, n)
    s = s.to_s
    s.length > n ? "#{s[0, n]}…" : s
  end

  def trim_params(method, params)
    return params unless method == "Network.requestWillBeSent"
    p = params.dup
    if (req = p["request"]) && req["postData"]
      p["request"] = req.merge("postData" => short(redact(req["postData"]), 8000))
    end
    if (init = p["initiator"]) && init["stack"]
      frames = Array(init.dig("stack", "callFrames")).first(5)
      p["initiator"] = init.merge("stack" => { "callFrames" => frames })
    end
    p
  end
end
