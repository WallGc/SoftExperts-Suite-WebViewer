# Navegador do app: janelas Win32, abas, split, popups, atalhos, menu, downloads.
# Porta do WindowController do app Node (refactor/src/main.js) para WebView2 puro.

require "tmpdir"
require_relative "win32"
require_relative "webview2"
require_relative "settings"
require_relative "exe_trace"
require_relative "doc_reader"
require_relative "extension_setup"
require_relative "app_update"
require_relative "suite_site"
require_relative "settings_window"
require_relative "update_window"

# Telas e links conferidos nos logs (cliques no menu do próprio SoftExpert, seção "Mais acessados")
# e no menu do sistema (WorkspaceMenuLogic/getMenusWorkspace) em 25/11/2026.
# Formato: page=<id da tela>,<produto>. Na versão nova DC021/DC003 viraram DC010 e WF007 virou WF022.
URL_DC010 = "workspace?page=1100350,73"
URL_DC005 = "workspace?page=1200255,73"
URL_DC006 = "workspace?page=1103825,73"
URL_WF008 = "workspace?page=1003011,104"
URL_WF003 = "workspace?page=108084,104"
URL_WF022 = "workspace?page=201206302,104"

WINDOW_TITLE = "SE Suite WebViewer"
CONTENT_ZOOM = 0.8

# Layout em pixels CSS (multiplicados pela escala de DPI)
MENU_BAR_HEIGHT = 32 # 1ª linha: menus + atalhos
TAB_BAR_HEIGHT = 38  # 2ª linha: abas
TOP_HEIGHT = MENU_BAR_HEIGHT + TAB_BAR_HEIGHT
SPLIT_HEADER_HEIGHT = 26
RESIZER_WIDTH = 6

Tab = Struct.new(:id, :title, :full_title, :manual, :left, :right, :ratio, :split_url, :pending_url, :secondary, :secondary_url, :secondary_ratio,
                 keyword_init: true)

# ============================================================================
# Laço de mensagens + fila para executar código na thread da UI
# ============================================================================
module UI
  WM_RUN_QUEUE = Win32::WM_APP + 1
  CLASS_NAME = "SESuiteWebViewerWindow"
  @queue = Queue.new
  @handlers = {} # hwnd(int) => objeto que responde a wndproc(msg, wp, lp) -> valor ou nil

  class << self
    attr_reader :msg_hwnd

    def init(icon_path, log)
      @log = log
      Win32.call(:SetProcessDpiAwarenessContext, Win32::DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
      Win32.call(:CoInitializeEx, 0, Win32::COINIT_APARTMENTTHREADED)

      @wndproc = Fiddle::Closure::BlockCaller.new(Win32::IP, [Win32::V, Win32::I, Win32::IP, Win32::IP]) do |hwnd, msg, wp, lp|
        dispatch(hwnd.to_i, msg & 0xFFFFFFFF, wp, lp)
      end

      @icon = File.exist?(icon_path) ? Win32.call(:LoadImageW, 0, Win32.wstr(icon_path), Win32::IMAGE_ICON, 0, 0,
                                                  Win32::LR_LOADFROMFILE | Win32::LR_DEFAULTSIZE) : 0
      @class_name = Win32.wstr(CLASS_NAME)
      wc = Fiddle::Pointer.malloc(80, Fiddle::RUBY_FREE)
      wc[0, 80] = [80, 0x3, @wndproc.to_i, 0, 0, Win32.hinstance.to_i,
                   @icon.to_i, Win32.call(:LoadCursorW, 0, Win32::IDC_ARROW).to_i, 0, 0,
                   Fiddle::Pointer[@class_name].to_i, @icon.to_i].pack("L<L<Q<l<l<Q<Q<Q<Q<Q<Q<Q<")
      Win32.call(:RegisterClassExW, wc)

      @msg_hwnd = create_window(parent: Win32::HWND_MESSAGE, style: 0, title: "sesuite-msg").to_i
    end

    attr_reader :icon

    def create_window(title:, style:, parent: 0)
      Win32.call(:CreateWindowExW, 0, @class_name, Win32.wstr(title), style,
                 Win32::CW_USEDEFAULT, Win32::CW_USEDEFAULT, 1280, 800, parent, 0, Win32.hinstance, 0)
    end

    def register(hwnd, obj) = @handlers[hwnd.to_i] = obj
    def unregister(hwnd) = @handlers.delete(hwnd.to_i)

    # Agenda um bloco para rodar na thread da UI (seguro a partir de qualquer thread)
    def post(&blk)
      @queue << blk
      Win32.call(:PostMessageW, @msg_hwnd, WM_RUN_QUEUE, 0, 0)
    end

    def run
      msg = Fiddle::Pointer.malloc(48, Fiddle::RUBY_FREE)
      while Win32.call(:GetMessageW, msg, 0, 0, 0).positive?
        Win32.call(:TranslateMessage, msg)
        Win32.call(:DispatchMessageW, msg)
      end
    end

    def quit = Win32.call(:PostQuitMessage, 0)

    private

    def dispatch(hwnd, msg, wp, lp)
      if hwnd == @msg_hwnd && msg == WM_RUN_QUEUE
        until @queue.empty?
          job = @queue.pop
          begin
            job.call
          rescue Exception => e
            @log.call("ERRO em tarefa da UI: #{e.class}: #{e.message} | #{e.backtrace&.first(4)&.join(' <- ')}")
          end
        end
        return 0
      end
      handler = @handlers[hwnd]
      if handler
        begin
          result = handler.wndproc(msg, wp, lp)
          return result unless result.nil?
        rescue Exception => e
          @log.call("ERRO no wndproc (msg 0x#{msg.to_s(16)}): #{e.class}: #{e.message} | #{e.backtrace&.first(4)&.join(' <- ')}")
        end
      end
      Win32.call(:DefWindowProcW, hwnd, msg, wp, lp)
    end
  end
end

# ============================================================================
# Aplicação (estado global: ambiente WebView2, janelas, downloads, protocolos)
# ============================================================================
class BrowserApp
  attr_reader :env, :windows, :chrome_html
  attr_accessor :session_bridge, :extension_setup, :on_site_configured
  attr_accessor :ai_engine, :ai_bridge, :ai_setup
  attr_reader :settings_window, :update_window

  def logger = @log

  # wait_ready: segura o conteúdo das abas até #mark_ready (ex.: logger DevTools conectado).
  # O processo do navegador só sobe quando a primeira view existe, por isso a barra de abas
  # é criada antes e só o conteúdo espera.
  def initialize(log:, chrome_html:, on_quit: nil, wait_ready: false)
    @log = log
    @chrome_html = chrome_html
    @on_quit = on_quit
    @windows = []
    @tab_seq = 0
    @ready = !wait_ready
    @ready_waiters = []
    @extension_setup = ExtensionSetup.new(root: File.expand_path("..", __dir__))
  end

  def when_ready(&blk) = @ready ? blk.call : @ready_waiters << blk
  def ready? = @ready

  def mark_ready
    return if @ready
    @ready = true
    @ready_waiters.each(&:call)
    @ready_waiters.clear
  end

  def log(cat, msg) = @log.line(cat, "--", msg)

  # Cria o ambiente WebView2 (inicia o processo do navegador). O bloco roda quando pronto.
  def start(loader_dll, user_data_dir, &on_env)
    @loader_dll, @user_data_dir = loader_dll, user_data_dir
    WebView2::Environment.create(loader_dll, user_data_dir) do |env|
      @env = env
      log("APP", "WebView2 Runtime #{env.browser_version}")
      on_env&.call
    end
  end

  # ---------------------------------------------------------- segundo plano (bandeja)
  # Fechar a última janela descarrega o WebView2 (processos do navegador) e mantém só o
  # conector de IA. Os ganchos são definidos pelo app.rb:
  #   keep_in_background: -> bool   before_last_close: -> (navegador ainda aberto)
  #   on_background: ->             on_restore: -> (novo ambiente já criado)
  attr_accessor :keep_in_background, :before_last_close, :on_background, :on_restore

  BACKGROUND_CDP_WAIT = 10

  def background? = !!@background
  def will_background? = !@exiting && !!@keep_in_background&.call

  # Chamado por MainWindow antes de fechar as views: o navegador ainda responde ao DevTools.
  def window_closing(win)
    return unless @windows == [win]
    @before_last_close&.call
  rescue StandardError => e
    log("APP", "falha ao preparar o fechamento: #{e.message}")
  end

  # Mostra a interface: traz a janela para frente ou, em segundo plano, recria o WebView2.
  def restore(section: nil)
    if @background
      return if @restoring
      @restoring = true
      log("APP", "reabrindo a interface a partir da bandeja")
      @ready = false # o conteúdo espera o DevTools reconectar (log e hook desde o início)
      create_environment do
        @on_restore&.call
        @background = false
        @restoring = false
        new_window(url: SuiteSite.homepage) { |win| open_settings(owner: win.hwnd, section: section) if section }
        Thread.new do
          sleep BACKGROUND_CDP_WAIT
          UI.post { mark_ready unless @ready }
        end
      end
    elsif (win = @windows.last)
      win.bring_to_front
      open_settings(owner: win.hwnd, section: section) if section
    end
  end

  # Encerra de vez (menu da bandeja ou versão nova assumindo).
  def exit_app
    @exiting = true
    @settings_window&.close
    @update_window&.close
    if @windows.empty?
      quit
    else
      @windows.dup.each(&:close_window)
    end
  end

  def quit
    @on_quit&.call
    UI.quit
  end

  private def enter_background
    @background = true
    @settings_window&.close
    @update_window&.close
    @on_background&.call
    @env&.release # sem views nem ambiente, os processos do WebView2 terminam
    @env = nil
    log("APP", "última janela fechada: em segundo plano (somente o conector de IA)")
    Thread.new do
      sleep 5
      GC.start
      # devolve ao Windows as páginas que o processo não usa mais
      Win32.call(:SetProcessWorkingSetSize, Win32.call(:GetCurrentProcess), -1, -1)
    end
  end

  private def create_environment(attempt = 1, &on_env)
    WebView2::Environment.create(@loader_dll, @user_data_dir, on_error: lambda { |message|
      if attempt < 10
        # o navegador anterior pode ainda estar terminando
        Thread.new do
          sleep 1
          UI.post { create_environment(attempt + 1, &on_env) }
        end
      else
        log("APP", "não foi possível reabrir a interface: #{message}")
        @restoring = false
        Win32.message_box("Não foi possível reabrir o SE Suite WebViewer: #{message}")
      end
    }) do |env|
      @env = env
      on_env&.call
    end
  rescue StandardError => e
    log("APP", "não foi possível reabrir a interface: #{e.message}")
    @restoring = false
  end

  def next_tab_id = "tab_#{@tab_seq += 1}"

  # ---------------------------------------------------------- janela de configurações

  # Uma única janela de configurações; section: geral | extensao | aplicativo
  def open_settings(owner: nil, section: nil)
    if @settings_window && !@settings_window.closed?
      @settings_window.show(section)
    else
      @settings_window = SettingsWindow.new(self, owner: owner, section: section)
    end
  end

  def settings_closed(win)
    @settings_window = nil if @settings_window == win
  end

  # ---------------------------------------------------------- janela de atualização

  def open_update(owner: nil, auto_check: true, auto_install: false)
    if @update_window && !@update_window.closed?
      @update_window.show(auto_check: auto_check, auto_install: auto_install)
    else
      @update_window = UpdateWindow.new(self, owner: owner, auto_check: auto_check, auto_install: auto_install)
    end
  end

  def update_window_closed(win)
    @update_window = nil if @update_window == win
  end

  # Modo de abertura de documentos escolhido nas configurações: vale para todas as janelas.
  def apply_reader_mode(fast)
    @reader_on = fast
    Settings.save_pref("modo", fast ? "Fast" : "Normal")
    @windows.each { |w| w.reader_mode = fast }
    log("LEITOR", "modo padrão alterado nas configurações: #{fast ? 'Fast (leitor do app)' : 'Normal (aplicativo padrão)'}")
  end

  # Primeiro endereço salvo nas configurações: abas na tela de endereço vão para o SE Suite.
  def site_configured
    @windows.each do |win|
      win.each_view { |view| view.navigate(SuiteSite.homepage) if view.source == SuiteSite::SETUP_URL }
    end
  end

  # ---------------------------------------------------------- extensão do navegador
  # "Abrir no navegador" depende da extensão (leva a sessão ao navegador). O estado é
  # verificado em segundo plano: a leitura dos perfis dos navegadores não trava a UI.

  def extension_ready? = !!@extension_ready

  def start_extension_monitor(interval: 20)
    Thread.new do
      loop do
        begin
          @extension_setup.bridge = @session_bridge
          update_extension_state(@extension_setup.status)
        rescue StandardError => e
          log("EXTENSAO", "verificação do estado falhou: #{e.message}")
        end
        sleep interval
      end
    end
  end

  # browsers: lista de ExtensionSetup#status (pode vir de qualquer thread)
  def update_extension_state(browsers)
    ready = Array(browsers).any? { |b| b[:host] && %w[connected paused update installed].include?(b[:state]) }
    UI.post do
      next if ready == @extension_ready
      @extension_ready = ready
      log("EXTENSAO", ready ? "extensão configurada: \"Abrir no navegador\" liberado" :
                             "extensão não configurada: \"Abrir no navegador\" indisponível")
      broadcast
    end
  end

  # reader_on: modo Normal/Fast da janela nova (padrão: o da janela de onde veio, ou o salvo)
  def new_window(url: nil, tab: nil, reader_on: @reader_on, &on_ready)
    w = MainWindow.new(self, initial_url: url, initial_tab: tab, reader_on: reader_on, &on_ready)
    @windows << w
    broadcast
    w
  end

  def window_closed(win)
    document_action_finished(win)
    @windows.delete(win)
    broadcast
    return unless @windows.empty?
    if will_background?
      enter_background
    else
      log("APP", "última janela fechada, encerrando")
      quit
    end
  end

  def broadcast
    @windows.each do |win|
      win.sync_chrome
      win.each_view { |view| reader_context(view) if view.data[:reader_id] }
    end
  end

  def other_window(except) = @windows.find { |w| w != except }

  # Só atualiza a tela de login após a primeira sincronização; formulários abertos ficam intactos.
  def refresh_login_pages(host)
    login = URI(SuiteSite.resolve("login"))
    @windows.each do |win|
      win.each_view do |view|
        uri = URI(view.source) rescue nil
        view.reload if uri&.host == host && uri.scheme == login.scheme && uri.port == login.port &&
          uri.path.sub(%r{/\z}, "") == login.path
      end
    end
  end

  # Rastreio do .exe (app.rb --trace-exe / --no-exec); cookies: ->(url) { "Cookie: ..." }
  attr_accessor :trace_exe, :no_exec, :trace_dir, :trace_cookies

  def open_external(url)
    log("PROTO", "abrindo no sistema: #{url}")
    if @trace_exe
      scheme = url[/\A([a-z][a-z0-9+.\-]*):/i, 1].to_s
      log("EXE-PROTO", "#{scheme}: tratado no Windows por #{ExeTrace.protocol_handler(scheme) || '(nenhum programa registrado)'}")
      jnlp = ExeTrace.jnlp_from(url)
      if jnlp
        log("EXE-JNLP", "link .jnlp decodificado do protocolo: #{jnlp}")
        Thread.new { ExeTrace.fetch_jnlp(jnlp, log: trace_log, keep_dir: @trace_dir, cookies: @trace_cookies) }
      end
    end
    Win32.shell_open(url)
  end

  # Executa um arquivo baixado (lançadores .exe do SoftExpert). Com traced: true tenta
  # CreateProcess para ter o pid; devolve o pid, :shell (abriu via ShellExecute) ou nil.
  def launch_file(path, traced: false)
    return Win32.shell_open(path) && nil unless traced
    pid = Process.spawn(path.tr("/", "\\"), chdir: File.dirname(path))
    Process.detach(pid)
    pid
  rescue SystemCallError => e
    log("EXE-PROC", "CreateProcess falhou (#{e.message}), abrindo via ShellExecute")
    Win32.shell_open(path)
    :shell
  end

  def trace_log = ->(cat, msg) { log(cat, msg) }


  # ---------------------------------------------------------- permissões do site
  # Pergunta uma vez por site + tipo e grava a resposta em browser_data/permissions.json.
  def handle_permission(win, req)
    origin = Settings.origin_of(req.uri)
    saved = Settings.permission_for(req.uri, req.kind_name)
    if saved
      saved == "allow" ? req.allow! : req.deny!
      log("PERM", "#{req.kind_name} #{saved == 'allow' ? 'permitida' : 'bloqueada'} (decisão salva) para #{origin}")
      return
    end

    key = "#{origin}|#{req.kind_name}"
    @perm_pending ||= {}
    entry = { req: req, done: req.defer }
    if @perm_pending[key] # já tem pergunta aberta para o mesmo site/tipo: responde junto
      @perm_pending[key] << entry
      return
    end
    @perm_pending[key] = [entry]
    UI.post do
      host = (URI(origin).host rescue nil) || origin
      answer = Win32.ask_yes_no_cancel(win&.hwnd, "#{host} quer:\n\n      #{req.kind_text}\n\n" \
                                                  "Sim  =  Permitir sempre\nNão  =  Bloquear sempre\n" \
                                                  "Cancelar  =  Bloquear só desta vez\n\n" \
                                                  "(Configurações > Aplicativo > Limpar permissões desfaz a escolha)",
                                       "Permissão do site")
      decision = { yes: "allow", no: "deny" }[answer]
      Settings.save_permission(req.uri, req.kind_name, decision) if decision
      log("PERM", "#{req.kind_name} para #{origin}: " +
                  { yes: "permitida (salvo)", no: "bloqueada (salvo)", cancel: "bloqueada só desta vez" }[answer])
      @perm_pending.delete(key).each do |e|
        begin
          decision == "allow" ? e[:req].allow! : e[:req].deny!
        ensure
          e[:done].call
        end
      end
    end
  end

  # Janela cuja barra de abas contém o ponto de tela (pixels físicos)
  def window_tabbar_at(x, y, except)
    @windows.each do |w|
      next if w == except
      ox, oy = Win32.client_origin_on_screen(w.hwnd)
      _, _, cw, = Win32.client_rect(w.hwnd)
      bar_top = oy + (MENU_BAR_HEIGHT * w.scale).round
      bar_bottom = oy + (TOP_HEIGHT * w.scale).round
      return w if x.between?(ox, ox + cw) && y.between?(bar_top - 14, bar_bottom + 14)
    end
    nil
  end

  # ---------------------------------------------------------- leitor de documentos no app
  # reader_on: modo da 1ª janela (preferences.json); cada janela tem o seu (MainWindow#reader_on)
  # reader_cookies: ->(url) { "a=b; ..." }
  attr_accessor :reader_on, :reader_cookies

  def reader_sessions = (@reader_sessions ||= {})

  def reader_wait_start(win)
    token = Object.new
    (@reader_waits ||= {})[token] = win
    UI.post { win.sync_chrome if @windows.include?(win) }
    token
  end

  def reader_waiting?(win) = (@reader_waits || {}).value?(win)

  # O Suite pode preparar o pacote por alguns segundos antes de iniciar o download.
  # Sinaliza a espera já no clique e transfere o indicador para o leitor quando ele abre.
  def document_action_started(view)
    win = view.data[:win]
    document_action_finished(win)
    entry = { wait_token: reader_wait_start(win), started: Process.clock_gettime(Process::CLOCK_MONOTONIC) }
    (@document_actions ||= {})[win] = entry
    Thread.new do
      sleep 30
      UI.post { document_action_finished(win) if @document_actions[win].equal?(entry) }
    end
  end

  def document_action_finished(win)
    entry = (@document_actions || {}).delete(win)
    reader_wait_finish(entry) if entry
  end

  def reader_action_take(win)
    entry = (@document_actions || {}).delete(win)
    if entry
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - entry[:started]
      log("PERF", "ação do Suite até o início do leitor: #{(elapsed * 1000).round} ms")
      entry.delete(:wait_token)
    else
      reader_wait_start(win)
    end
  end

  def reader_wait_finish(entry)
    token = entry.delete(:wait_token) or return
    UI.post do
      win = (@reader_waits || {}).delete(token)
      win.sync_chrome if win && @windows.include?(win)
    end
  end

  # Protocolos do SoftExpert (sesuite-file-net:, urigeneric:...). Depois que o lançador .exe roda
  # uma vez, o SoftExpert chama direto "sesuite-file-net:<base64 do .jnlp>" em vez de baixar o .exe.
  # Modo Fast: abre no leitor do app; modo Normal: Windows abre no aplicativo padrão.
  def handle_protocol(url, view = nil)
    win = view&.data&.dig(:win) || @windows.first
    jnlp = win&.reader_on && @reader_cookies && ExeTrace.jnlp_from(url)
    unless jnlp
      document_action_finished(win)
      return open_external(url)
    end
    log("PROTO", "#{url[0, 60]}… -> modo Fast (leitor do app)")
    start_reader(win, view, jnlp, original: -> { open_external(url) })
  end

  def start_reader(win, view, jnlp, original: nil)
    entry = { exe: nil, launch: false, session: nil, original: original, wait_token: reader_action_take(win) }
    log("LEITOR", "abrindo documento no app (modo leitura): #{jnlp}")
    show = lambda do |session| # abre o painel uma vez (cedo, se houver conversão do Office)
      UI.post do
        next if entry[:session]
        entry[:session] = session
        reader_sessions[session[:id]] = entry
        win.open_reader(view, DocReader.viewer_url(session[:id]))
      end
    end
    Thread.new do
      session = DocReader.prepare(jnlp, cookies: @reader_cookies, log: trace_log) { |early| show.(early) }
      show.(session)
    rescue StandardError, ScriptError => e
      UI.post do
        log("LEITOR", "não deu para ler no app (#{e.class}: #{e.message}) — abrindo no aplicativo original")
        reader_launch_original(entry)
      end
    end
    entry
  end

  def reader_launch_original(entry)
    reader_wait_finish(entry)
    entry[:session][:checkin] = nil if entry[:session] # quem libera o arquivo agora é o aplicativo original
    if entry[:original] # veio pelo protocolo sesuite-file-net: -> repassa ao Windows
      entry[:original].call
    elsif entry[:exe]
      launch_file(entry[:exe])
    elsif entry[:session]&.dig(:local_package)
      session = entry[:session]
      item = DocReader.selected_file(session)
      dir = Dir.mktmpdir("sesuite-original-")
      name = File.basename(item[:name]).gsub(/[<>:"\/\\|?*\x00-\x1f]/, "_").sub(/[. ]+\z/, "")
      destination = File.join(dir, name.empty? ? item[:file] : name)
      FileUtils.cp(File.join(session[:dir], item[:file]), destination)
      launch_file(destination)
    else
      entry[:launch] = true # executa quando o download do .exe terminar
    end
  end

  # Mensagens do viewer.html (só aceitas de páginas do leitor)
  def reader_download_state(entry)
    session = entry[:session]
    item = DocReader.selected_file(session)
    if !session[:download_allowed]
      { allowed: false, reason: "Download desativado pelo SoftExpert para este documento." }
    elsif entry[:downloading]
      { allowed: false, reason: "Salvando arquivo..." }
    elsif !File.file?(File.join(session[:dir], item[:file]))
      { allowed: false, reason: "Arquivo indisponível. Reabra o documento para baixar." }
    else
      { allowed: true, reason: "Baixar arquivo original" }
    end
  end

  def reader_context(view)
    win = view.data[:win]
    entry = reader_sessions[view.data[:reader_id]]
    return unless entry && win
    download = reader_download_state(entry)
    view.post_json(type: "reader_context", embedded: %i[right secondary].include?(view.data[:role]),
                   export: reader_export_state(entry), word: OfficeConvert::WORD_EXTS.include?(DocReader.selected_file(entry[:session])[:ext]),
                   windows: reader_windows(win), download: download[:allowed], downloadReason: download[:reason])
  end

  def reader_windows(win)
    @windows.reject { |w| w == win }.map do |w|
      { id: w.hwnd.to_s, label: "#{w.window_label.capitalize} — #{w.active_tab&.full_title || 'Sem título'}" }
    end
  end

  def reader_message(msg, view = nil)
    entry = reader_sessions[msg["doc"].to_s] or return
    return unless view && !view.closed? && view.data[:reader_id] == msg["doc"].to_s
    title = entry[:session][:title]
    case msg["action"]
    when "contexto" then reader_context(view)
    when "abrir_menu" then view.data[:win].show_reader_menu(view, msg)
    when "abrir_guia", "abrir_janela"
      win = view.data[:win]
      target_id = msg["window"].to_s
      target = @windows.find { |w| w != win && w.hwnd.to_s == target_id } unless target_id.empty?
      if msg["action"] == "abrir_janela" && !target_id.empty? && !target
        reader_context(view)
        Win32.message_box("A janela selecionada foi fechada. Selecione outro destino.")
        return
      end
      win.move_reader(view, new_window: msg["action"] == "abrir_janela", target: target)
    when "select_file"
      index = msg["index"]
      files = entry[:session][:files] || []
      return unless index.is_a?(Integer) && index.between?(0, files.size - 1)
      entry[:session][:selected] = index
      reader_context(view)
      view.data[:win].sync_chrome
    when "export"
      reader_export(entry, view)
    when "download"
      reader_download(entry, view)
    when "abrir_original"
      log("LEITOR", "usuário pediu o aplicativo original: #{title}")
      reader_launch_original(entry)
    when "aberto"
      reader_wait_finish(entry)
      log("LEITOR", "exibido no app: #{title}")
    when "erro"
      reader_wait_finish(entry)
      log("LEITOR", "erro ao exibir #{title}: #{msg['erro']}")
    end
  end

  def reader_download(entry, view)
    return if entry[:downloading]
    availability = reader_download_state(entry)
    unless availability[:allowed]
      view.post_json(type: "download_result", status: "blocked", message: availability[:reason])
      reader_context(view)
      view.data[:win].sync_chrome
      return
    end
    entry[:downloading] = true
    begin
      session = entry[:session]
      item = DocReader.selected_file(session)
      source = File.join(session[:dir], item[:file])
      name = File.basename(item[:name]).to_s.gsub(/[<>:"\/\\|?*\x00-\x1f]/, "_").sub(/[. ]+\z/, "")
      name = item[:file] if name.empty?
      path = Win32.save_file_dialog(view.data[:win].hwnd, name, "Baixar arquivo original")
      if path
        FileUtils.cp(source, path)
        log("DOWNLOAD", "documento salvo: #{path}")
        view.post_json(type: "download_result", status: "saved", message: "Arquivo salvo em #{path}")
      else
        view.post_json(type: "download_result", status: "cancelled")
      end
    rescue StandardError => e
      log("DOWNLOAD", "falha ao salvar documento: #{e.message}")
      view.post_json(type: "download_result", status: "error", message: "Não foi possível salvar o arquivo. Verifique a pasta de destino e tente novamente.")
    ensure
      entry[:downloading] = false
      reader_context(view) unless view.closed?
      view.data[:win].sync_chrome
    end
  end

  def reader_export_state(entry)
    item = DocReader.selected_file(entry[:session])
    OfficeConvert::WORD_EXTS.include?(item[:ext]) && !item[:pending] && !entry[:exporting] &&
      (item[:render_ext] == ".pdf" || OfficeConvert.available?("Word"))
  end

  def reader_export(entry, view)
    return unless reader_export_state(entry)
    session = entry[:session]
    item = DocReader.selected_file(session)
    name = File.basename(item[:name]).sub(/\.[^.]+\z/, ".pdf").gsub(/[<>:"\/\\|?*\x00-\x1f]/, "_")
    path = Win32.save_file_dialog(view.data[:win].hwnd, name, "Exportar Word para PDF")
    return reader_context(view) unless path
    entry[:exporting] = true
    reader_context(view)
    view.data[:win].sync_chrome
    Thread.new do
      begin
        source = if item[:render_ext] == ".pdf"
                   File.join(session[:dir], item[:render_file])
                 else
                   OfficeConvert.convert(File.join(session[:dir], item[:file]), vars: item[:vars] || {})
                 end
        FileUtils.cp(source, path)
        message = "PDF exportado para #{path}"
        log("LEITOR", message)
      rescue StandardError => e
        message = "Não foi possível exportar para PDF: #{e.message}"
        log("LEITOR", message)
      ensure
        UI.post do
          entry[:exporting] = false
          unless view.closed?
            view.post_json(type: "download_result", message: message)
            reader_context(view)
            view.data[:win].sync_chrome
          end
        end
      end
    end
  end

  def reader_closed(id)
    entry = reader_sessions.delete(id) or return
    reader_wait_finish(entry)
    log("LEITOR", "leitor fechado: #{entry[:session][:title]}")
    DocReader.cleanup(entry[:session], log: trace_log)
  end

  # ---------------------------------------------------------- downloads
  def handle_download(win, req, view = nil)
    if req.filename.downcase.end_with?(".exe")
      dir = Dir.mktmpdir("urigeneric_")
      path = File.join(dir, req.filename)
      req.path = path
      req.handled!
      log("DOWNLOAD", "EXE aceito automaticamente: #{req.filename} -> #{dir}")
      info = @trace_exe ? { url: req.uri, mime: req.mime_type, disposition: req.content_disposition, total: req.total_bytes } : nil
      # Leitor no app: o .exe é baixado (fica guardado para "Abrir no aplicativo original"),
      # mas o documento abre no painel em modo leitura
      jnlp = win&.reader_on && @reader_cookies && ExeTrace.jnlp_from(req.filename)
      entry = jnlp ? start_reader(win, view, jnlp) : nil
      req.on_completed do |final, ok|
        document_action_finished(win) unless entry
        if ok && entry
          ExeTrace.analyze(final, log: trace_log, keep_dir: @trace_dir, info: info, cookies: @trace_cookies) if @trace_exe
          entry[:exe] = final
          if entry[:launch]
            log("LEITOR", "abrindo no aplicativo original: #{final}")
            launch_file(final)
          else
            log("DOWNLOAD", "EXE guardado sem executar (documento aberto no leitor do app)")
          end
        elsif ok && @trace_exe
          ExeTrace.analyze(final, log: trace_log, keep_dir: @trace_dir, info: info, cookies: @trace_cookies)
          if @no_exec
            log("DOWNLOAD", "EXE concluído, NÃO executado (--no-exec): #{final}")
          else
            log("DOWNLOAD", "EXE concluído, executando com rastreio: #{final}")
            how = launch_file(final, traced: true)
            ExeTrace.watch(path: final, pid: how.is_a?(Integer) ? how : nil, log: trace_log) if how
          end
        elsif ok
          log("DOWNLOAD", "EXE concluído, executando: #{final}")
          launch_file(final)
        else
          log("DOWNLOAD", "EXE cancelado/interrompido: #{req.filename}")
        end
      end
      return
    end

    if win&.reader_on && req.filename.downcase.end_with?(".zip")
      entry = { wait_token: reader_action_take(win) }
      dir = Dir.mktmpdir("sesuite-pacote-")
      req.path = File.join(dir, "pacote.zip")
      req.handled!
      req.on_completed do |final, ok|
        Thread.new do
          begin
            if ok
              shown = false
              show = lambda do |session|
                UI.post do
                  next if shown
                  shown = true
                  entry[:session] = session
                  reader_sessions[session[:id]] = entry
                  win.open_reader(view, DocReader.viewer_url(session[:id]))
                end
              end
              session = DocReader.prepare_package(final, name: req.filename, log: trace_log) { |early| show.call(early) }
              show.call(session)
            else
              reader_wait_finish(entry)
            end
          rescue StandardError => e
            reader_wait_finish(entry)
            log("LEITOR", "falha ao abrir pacote: #{e.message}")
            UI.post { Win32.message_box("Não foi possível abrir o pacote: #{e.message}") }
          ensure
            FileUtils.rm_rf(dir)
          end
        end
      end
      return
    end

    done = req.defer
    UI.post do
      path = Win32.save_file_dialog(win.hwnd, req.default_path)
      if path
        req.path = path
        req.handled!
        log("DOWNLOAD", "salvando #{req.filename} em #{path}")
        req.on_completed { |final, ok| log("DOWNLOAD", "#{ok ? 'concluído' : 'interrompido'}: #{final}") }
      else
        req.cancel!
        log("DOWNLOAD", "cancelado pelo usuário: #{req.filename}")
      end
    ensure
      done.call
    end
  end
end

# ============================================================================
# Janela principal: barra de abas (view "chrome") + views de conteúdo
# ============================================================================
class MainWindow
  attr_reader :hwnd, :tabs, :scale, :reader_on

  MENU = [
    ["Opções", [
      ["Renomear Aba Atual\tCtrl+E", :rename],
      ["Nova Janela\tCtrl+N", :new_window],
      ["Nova Aba\tCtrl+Shift+N", :new_tab_home],
      ["Atualizar\tF5", :refresh],
      nil,
      ["Iframe no Navegador\tCtrl+P", :iframe_in_browser],
      ["Abrir no Navegador Padrão\tCtrl+Shift+P", :open_in_browser],
      nil,
      ["Fechar Aba Atual\tCtrl+W", :close_active_tab],
      nil,
      ["Configurações...", :settings],
      ["Integrações com IA...", [:settings, "ia"]],
      ["Sair", :quit]
    ]],
    ["Atalhos", []]
  ].freeze

  def menu_items
    MENU.map do |label, items|
      next [label, items] unless label == "Atalhos"
      [label, Settings.shortcuts.each_with_index.flat_map do |link, index|
        number = index + 1
        [["#{link['label']} [Nesta aba]\tCtrl+#{number}", [:navigate_current, link["url"]]],
         ["#{link['label']} [Nova aba]\tCtrl+Alt+#{number}", [:new_tab, link["url"]]], nil]
      end + [["Configurar atalhos...", [:settings, "atalhos"]]]]
    end
  end

  SHORTCUTS = [
    { label: "Atualizar", cmd: :refresh, title: "Atualizar aba e painel (F5)" },
    { label: "Abrir no navegador", cmd: :open_in_browser, title: "Abrir a página atual no navegador padrão (Ctrl+Shift+P)" }
  ].freeze

  # Script que detecta o iframe da página e mostra o botão fixo "Abrir iframe em nova guia".
  IFRAME_WATCH_JS = File.read(File.join(__dir__, "iframe_watch.js"), encoding: "UTF-8")

  def initialize(app, initial_url: nil, initial_tab: nil, reader_on: false, &on_ready)
    @app = app
    @reader_on = !!reader_on # modo Normal/Fast é desta janela
    @tabs = []
    @active_id = nil
    @temp_views = []
    @chrome = nil
    @chrome_ready = false
    @commands = {}

    @hwnd = UI.create_window(title: WINDOW_TITLE, style: Win32::WS_OVERLAPPEDWINDOW | Win32::WS_CLIPCHILDREN).to_i
    UI.register(@hwnd, self)
    @scale = Win32.dpi_scale(@hwnd)
    apply_theme
    Win32.call(:SendMessageW, @hwnd, Win32::WM_SETICON, 0, UI.icon.to_i) unless UI.icon.to_i.zero?
    Win32.call(:SendMessageW, @hwnd, Win32::WM_SETICON, 1, UI.icon.to_i) unless UI.icon.to_i.zero?
    build_menu
    Win32.call(:ShowWindow, @hwnd, Win32::SW_MAXIMIZE)

    # A barra de abas é criada PRIMEIRO: assim ela é o único filho da janela nesse
    # momento (GW_CHILD) e depois pode ser mantida no fundo da ordem Z.
    app.env.create_view(@hwnd) do |view|
      @chrome = view
      @chrome_hwnd = Win32.call(:GetWindow, @hwnd, Win32::GW_CHILD).to_i
      view.data[:role] = :chrome
      view.data[:win] = self
      view.configure(devtools: false, context_menus: false, zoom_control: false, status_bar: false)
      view.on_web_message { |msg| on_chrome_message(msg) }
      view.on_accelerator_key { |vk, kind, handled| handled.call if kind_down?(kind) && shortcut(vk) }
      view.navigate_to_string(app.chrome_html)
      layout
      app.when_ready do
        if initial_tab
          attach_tab(initial_tab)
        else
          new_tab(initial_url || SuiteSite.homepage)
        end
        layout
        on_ready&.call(self)
      end
    end
  end

  def log(cat, who, msg) = @app.logger.line(cat, who, msg)

  def active_tab = @tabs.find { |t| t.id == @active_id }

  def window_label = "janela #{@app.windows.index(self).to_i + 1}"

  # ---------------------------------------------------------- Win32

  def wndproc(msg, wp, lp)
    case msg
    when Win32::WM_SIZE
      layout
      0
    when Win32::WM_MOVE, Win32::WM_MOVING
      each_view(&:notify_parent_moved)
      nil
    when Win32::WM_SETFOCUS
      active_tab&.left&.focus
      0
    when Win32::WM_COMMAND
      cmd = @commands[wp & 0xFFFF]
      run_command(cmd) if cmd
      0
    when 0x0100, 0x0104 # WM_KEYDOWN / WM_SYSKEYDOWN com foco na própria janela
      shortcut(wp) ? 0 : nil
    when Win32::WM_GETMINMAXINFO
      Fiddle::Pointer.new(lp)[24, 8] = [(900 * @scale).round, (600 * @scale).round].pack("l<2")
      0
    when Win32::WM_DPICHANGED
      @scale = ((wp >> 16) & 0xFFFF) / 96.0
      l, t, r, b = Fiddle::Pointer.new(lp)[0, 16].unpack("l<4")
      Win32.call(:SetWindowPos, @hwnd, 0, l, t, r - l, b - t, 0x14)
      layout
      0
    when Win32::WM_SETTINGCHANGE
      # usuário trocou claro/escuro no Windows: barra de título e menus acompanham
      # (a barra de abas acompanha sozinha via prefers-color-scheme)
      apply_theme if !lp.zero? && Win32.read_wstr(lp) == "ImmersiveColorSet"
      nil
    when Win32::WM_CLOSE
      close_window
      0
    end
  end

  def bring_to_front
    Win32.call(:ShowWindow, @hwnd, Win32::SW_RESTORE) unless Win32.call(:IsIconic, @hwnd).zero?
    Win32.call(:SetForegroundWindow, @hwnd)
  end

  def apply_theme
    Win32.title_bar_theme(@hwnd, Win32.system_dark?)
    Win32.follow_system_menu_theme
  end

  # Os menus não usam a barra de menu nativa (que o Windows sempre desenha clara):
  # são botões na barra de abas (HTML, segue o tema) que abrem menus suspensos nativos.
  def build_menu
    @popups&.each_value { |menu| Win32.call(:DestroyMenu, menu) }
    @commands = {}
    @popups = {}
    id = 1000
    menu_items.each do |label, items|
      pop = Win32.call(:CreatePopupMenu)
      items.each do |item|
        if item.nil?
          Win32.call(:AppendMenuW, pop, Win32::MF_SEPARATOR, 0, 0)
        else
          id += 1
          @commands[id] = item[1]
          Win32.call(:AppendMenuW, pop, Win32::MF_STRING, id, Win32.wstr(item[0]))
        end
      end
      @popups[label] = pop
    end
  end

  # x, y: canto inferior esquerdo do botão, em pixels CSS da barra de abas
  def show_menu(name, x, y)
    pop = @popups[name] or return
    @commands.each do |id, cmd|
      enabled = command_enabled(cmd)
      next if enabled.nil?
      Win32.call(:EnableMenuItem, pop, id, Win32::MF_BYCOMMAND | (enabled ? Win32::MF_ENABLED : Win32::MF_GRAYED))
    end
    ox, oy = Win32.client_origin_on_screen(@hwnd)
    id = Win32.popup_menu(pop, @hwnd, ox + (x.to_f * @scale).round, oy + (y.to_f * @scale).round)
    @chrome&.post_json(type: "menu_closed")
    cmd = @commands[id]
    cmd ? run_command(cmd) : active_tab&.left&.focus
  end

  def reader_menu_items(view = active_tab&.right || active_tab&.left)
    windows = @app.reader_windows(self)
    window_item = { label: "Abrir em nova janela", action: "abrir_janela" }
    unless windows.empty?
      window_item = { label: "Abrir em nova janela", items: [
        { label: "Nova janela", action: "abrir_janela" },
        *windows.map { |w| { label: w[:label], action: "abrir_janela", window: w[:id] } }
      ] }
    end
    items = [{ label: "Abrir no aplicativo original", action: "abrir_original" },
             { label: "Abrir em nova guia", action: "abrir_guia" }, window_item]
    entry = @app.reader_sessions[view&.data&.dig(:reader_id)]
    items << { label: "Baixar arquivo", action: "download", disabled: !@app.reader_download_state(entry)[:allowed] } if entry
    items
  end

  # Menu nativo: aparece sobre as views de conteúdo e fecha ao escolher, clicar fora ou usar Esc.
  def show_reader_menu(view, msg, from_chrome: false)
    doc = view.data[:reader_id]
    return if view.closed? || !@app.reader_sessions.key?(doc) || view.data[:win] != self
    menu = Win32.call(:CreatePopupMenu)
    commands = {}
    append = lambda do |parent, items|
      items.each do |item|
        label = Win32.wstr(item[:label].gsub("&", "&&"))
        if item[:items]
          child = Win32.call(:CreatePopupMenu)
          append.call(child, item[:items])
          Win32.call(:AppendMenuW, parent, Win32::MF_POPUP, child, label)
        else
          id = commands.size + 1
          commands[id] = item.slice(:action, :window).transform_keys(&:to_s)
          flags = Win32::MF_STRING | (item[:disabled] ? Win32::MF_GRAYED : 0)
          Win32.call(:AppendMenuW, parent, flags, id, label)
        end
      end
    end
    append.call(menu, reader_menu_items(view))
    ox, oy = Win32.client_origin_on_screen(@hwnd)
    left, top = from_chrome ? [0, 0] : view.bounds.first(2)
    factor = @scale * (from_chrome ? 1 : view.zoom)
    id = Win32.popup_menu(menu, @hwnd, ox + left + (msg["x"].to_f * factor).round,
                          oy + top + (msg["y"].to_f * factor).round)
    if (command = commands[id])
      @app.reader_message(command.merge("doc" => doc), view)
    else
      view.focus unless view.closed?
    end
  ensure
    Win32.call(:DestroyMenu, menu) if menu && menu.to_i != 0
  end

  # true/false para comandos que dependem do estado; nil para os sempre disponíveis.
  def command_enabled(cmd)
    case cmd
    when :iframe_in_browser then !active_iframe_src.nil?
    when :open_in_browser then @app.extension_ready?
    end
  end

  def active_iframe_src = active_tab&.left&.data&.dig(:iframe_src)

  # Aplicado pela janela de configurações (modo padrão para todas as janelas).
  def reader_mode=(fast)
    @reader_on = fast
    sync_chrome
  end

  def run_command(cmd)
    name, arg = Array(cmd)
    case name
    when :settings then @app.open_settings(owner: @hwnd, section: arg)
    when :rename then start_rename
    when :new_window then @app.new_window(url: SuiteSite.homepage, reader_on: @reader_on)
    when :new_tab_home then new_tab(SuiteSite.homepage)
    when :new_tab then new_tab(arg)
    when :navigate_current then navigate_current(arg)
    when :refresh then refresh
    when :iframe_in_browser then open_iframe_in_browser
    when :open_in_browser then open_current_in_browser
    when :close_active_tab then close_tab(@active_id) if @active_id
    when :toggle_reader
      # só esta janela muda; o modo escolhido fica salvo para a próxima vez que o app abrir
      @reader_on = !@reader_on
      @app.reader_on = @reader_on
      Settings.save_pref("modo", @reader_on ? "Fast" : "Normal")
      sync_chrome # botão Normal/Fast na 1ª linha desta janela
      log("LEITOR", "--", "#{window_label}: " + (@reader_on ? "modo Fast: documentos abrem no leitor do app" :
                                                "modo Normal: documentos abrem no aplicativo padrão (Word, Excel...)"))
    when :quit then @app.windows.dup.each(&:close_window)
    end
  end

  def kind_down?(kind) = [WebView2::KEY_DOWN, WebView2::SYSTEM_KEY_DOWN].include?(kind)

  # Atalhos (iguais ao app Node). Retorna true se tratou.
  def shortcut(vk)
    ctrl = Win32.key_down?(Win32::VK_CONTROL)
    shift = Win32.key_down?(Win32::VK_SHIFT)
    alt = Win32.key_down?(Win32::VK_MENU)
    cmd =
      if vk == 0x74 && !ctrl && !alt then :refresh # F5
      elsif ctrl && !shift && (0x31..0x39).include?(vk) && (link = Settings.shortcuts[vk - 0x31])
        [alt ? :new_tab : :navigate_current, link["url"]]
      elsif ctrl && alt && !shift && vk == 0x4D then :toggle_reader # M
      elsif ctrl && !alt && !shift
        case vk
        when 0x45 then :rename          # E
        when 0x4E then :new_window      # N
        when 0x50 then :iframe_in_browser # P
        when 0x57 then :close_active_tab  # W
        end
      elsif ctrl && shift && !alt
        case vk
        when 0x4E then :new_tab_home      # N
        when 0x50 then :open_in_browser   # P
        end
      end
    return false unless cmd
    UI.post { run_command(cmd) } # fora do handler do WebView2
    true
  end

  # ---------------------------------------------------------- layout

  def content_rect
    _, _, w, h = Win32.client_rect(@hwnd)
    top = (TOP_HEIGHT * @scale).round
    [0, top, w, [h, top + 100].max]
  end

  def layout
    return if @hwnd.zero?
    _, _, w, h = Win32.client_rect(@hwnd)
    return if w <= 0 || h <= 0
    top = (TOP_HEIGHT * @scale).round
    header = (SPLIT_HEADER_HEIGHT * @scale).round
    rz = (RESIZER_WIDTH * @scale).round
    h = [h, top + 100].max

    if @chrome
      @chrome.bounds = [0, 0, w, h]
      Win32.call(:SetWindowPos, @chrome_hwnd, Win32::HWND_BOTTOM, 0, 0, 0, 0,
                 Win32::SWP_NOMOVE | Win32::SWP_NOSIZE | Win32::SWP_NOACTIVATE) unless @chrome_hwnd.to_i.zero?
    end

    @split_css = nil
    @secondary_css = nil
    @tabs.each do |tab|
      active = tab.id == @active_id
      secondary_width = tab.secondary ? (w * (tab.secondary_ratio || Settings.pref("secondary_ratio") || 0.20)).floor : 0
      available = w - (tab.secondary ? secondary_width + rz : 0)
      if tab.right
        lw = ((available - rz) * (tab.ratio || Settings::DEFAULT_SPLIT_RATIO)).floor
        rw = available - lw - rz
        tab.left&.bounds = [0, top, lw, h]
        tab.right.bounds = [lw + rz, top + header, available, h]
        tab.right.visible = active
        @split_css = { leftWidth: (lw / @scale).round, rightWidth: (rw / @scale).round, resizerWidth: RESIZER_WIDTH } if active
      else
        tab.left&.bounds = [0, top, available, h]
      end
      tab.left&.visible = active
      if tab.secondary
        tab.secondary.bounds = [available + rz, top + header, w, h]
        tab.secondary.visible = active
      end
      if active
        @secondary_css = tab.secondary ? { left: ((available + rz) / @scale).round,
          width: (secondary_width / @scale).round, resizerWidth: RESIZER_WIDTH } : nil
      end
    end
    @temp_views.each { |v| v.bounds = [0, top, w, h] }
  end

  def sync_chrome
    return unless @chrome && @chrome_ready
    @chrome.post_json(
      type: "state",
      tabs: @tabs.map do |t|
        { id: t.id, title: t.title.to_s[0, 30], fullTitle: t.full_title, split: !t.right.nil?, ratio: t.ratio,
          loading: !!(t.left.nil? || t.left.data[:loading] || t.right&.data&.dig(:loading) || t.secondary&.data&.dig(:loading)) }
      end,
      active: @active_id, split: @split_css, secondary: @secondary_css, windowCount: @app.windows.size, menus: MENU.map(&:first),
      shortcuts: SHORTCUTS.map { |s| shortcut_state(s) },
      readerWaiting: @app.reader_waiting?(self),
      iframe: !active_iframe_src.nil?,
      update: AppUpdate.state,
      mode: @reader_on ? "Fast" : "Normal",
      reader: split_reader_state
    )
  end

  def shortcut_state(shortcut)
    state = { label: shortcut[:label], title: shortcut[:title] }
    if shortcut[:cmd] == :open_in_browser && !@app.extension_ready?
      state.merge!(disabled: true, tipTitle: "Requer a extensão do navegador",
                   tipText: "Configure a extensão para abrir a página com a sua sessão no navegador.",
                   tipAction: "Configurar", tipSection: "extensao")
    end
    state
  end

  def split_reader_state
    view = active_tab&.right
    entry = @app.reader_sessions[view&.data&.dig(:reader_id)]
    return nil unless entry
    download = @app.reader_download_state(entry)
    { doc: entry[:session][:id], word: OfficeConvert::WORD_EXTS.include?(DocReader.selected_file(entry[:session])[:ext]), export: @app.reader_export_state(entry), download: download[:allowed], downloadReason: download[:reason], windows: @app.reader_windows(self) }
  end

  def refresh_ui
    layout
    sync_chrome
  end

  def each_view(&blk)
    [@chrome, *@tabs.flat_map { |t| [t.left, t.right, t.secondary] }, *@temp_views].compact.reject(&:closed?).each(&blk)
  end

  # ---------------------------------------------------------- mensagens da barra de abas

  def on_chrome_message(msg)
    case msg["type"]
    when "ready" then @chrome_ready = true; sync_chrome
    when "switch" then switch_tab(msg["id"])
    when "new_tab" then new_tab(SuiteSite.homepage)
    when "close" then UI.post { close_tab(msg["id"]) }
    when "rename" then rename_tab(msg["id"], msg["title"])
    when "rename_cancel" then active_tab&.left&.focus
    when "reorder" then reorder_tab(msg["id"], msg["index"])
    when "drag_end" then UI.post { handle_tab_drag_end(msg) }
    when "split_close" then UI.post { close_split(active_tab, target: msg["panel"] == "secondary" ? :secondary : :right) }
    when "secondary_ratio"
      tab = active_tab
      if tab&.secondary
        tab.secondary_ratio = msg["ratio"].to_f.clamp(0.15, 0.40)
        Settings.save_pref("secondary_ratio", tab.secondary_ratio) if msg["final"]
        refresh_ui
      end
    when "split_favorites" then UI.post { show_split_favorites(msg) }
    when "split_promote" then UI.post { promote_split(active_tab, target: msg["panel"] == "secondary" ? :secondary : :right) }
    when "reader_action"
      view = active_tab&.right
      if view && DocReader.viewer_page?(view.source)
        UI.post do
          if msg["action"] == "abrir_menu"
            show_reader_menu(view, msg, from_chrome: true)
          else
            @app.reader_message(msg.merge("doc" => view.data[:reader_id]), view)
          end
        end
      end
    when "split_ratio" then set_split_ratio(msg["ratio"], msg["final"])
    when "menu" then UI.post { show_menu(msg["name"], msg["x"], msg["y"]) } # menu é modal: fora do handler
    when "install_update" then UI.post { @app.open_update(owner: @hwnd, auto_check: false, auto_install: true) }
    when "toggle_mode" then UI.post { run_command(:toggle_reader) }
    when "open_settings" then UI.post { run_command([:settings, msg["section"]]) }
    when "shortcut"
      sc = SHORTCUTS[msg["index"].to_i]
      UI.post { run_command(sc[:cmd]) } if sc
    end
  end

  # ---------------------------------------------------------- abas

  def new_tab(url, label = "Carregando...")
    url = SuiteSite.resolve(url)
    tab = Tab.new(id: @app.next_tab_id, title: label, full_title: label, manual: false, ratio: Settings::DEFAULT_SPLIT_RATIO,
                  pending_url: url)
    @tabs << tab
    @active_id ||= tab.id # nova aba abre em segundo plano; só vira ativa se for a primeira da janela
    sync_chrome
    @app.env.create_view(@hwnd) do |view|
      if @tabs.include?(tab)
        setup_content_view(view, role: :left)
        tab.left = view
        navigate_view(view, tab.pending_url) if tab.pending_url
        switch_tab(tab.id) if tab.id == @active_id
        refresh_ui
      else
        view.close # aba fechada antes da view ficar pronta
      end
    end
    tab
  end

  def promote_to_tab(view)
    title = view.title
    title = "Nova Aba" if title.empty?
    view.data[:role] = :left
    view.data[:win] = self
    view.data.delete(:origin)
    @temp_views.delete(view)
    tab = Tab.new(id: @app.next_tab_id, title: title, full_title: title, manual: false, left: view,
                  ratio: Settings::DEFAULT_SPLIT_RATIO)
    @tabs << tab
    @active_id ? refresh_ui : switch_tab(tab.id) # em segundo plano, como new_tab
    tab
  end

  def switch_tab(id)
    return unless @tabs.any? { |t| t.id == id }
    @active_id = id
    refresh_ui
    active_tab&.left&.focus
  end

  def close_tab(id)
    if @tabs.size <= 1
      close_window
      return
    end
    idx = @tabs.index { |t| t.id == id }
    return unless idx
    tab = @tabs.delete_at(idx)
    @active_id = @tabs[[idx, @tabs.size - 1].min].id if @active_id == id
    tab.left&.close
    tab.right&.close
    tab.secondary&.close
    refresh_ui
    active_tab&.left&.focus
  end

  def rename_tab(id, title)
    tab = @tabs.find { |t| t.id == id }
    return unless tab && !title.to_s.strip.empty?
    tab.manual = true
    tab.title = title[0, 30]
    tab.full_title = title
    sync_chrome
    active_tab&.left&.focus
  end

  def start_rename
    return unless @chrome
    @chrome.focus
    @chrome.post_json(type: "rename_start")
  end

  def reorder_tab(id, index)
    old = @tabs.index { |t| t.id == id }
    return unless old
    new_idx = index.to_i.clamp(0, @tabs.size - 1)
    return if old == new_idx
    @tabs.insert(new_idx, @tabs.delete_at(old))
    sync_chrome
  end

  def navigate_current(url)
    url = SuiteSite.resolve(url)
    v = active_tab&.left
    navigate_view(v, url) if v
  end

  def refresh
    tab = active_tab or return
    tab.left&.reload
    tab.secondary&.reload
    tab.right&.reload
  end

  # Sem a extensão o navegador abriria sem a sessão: leva às configurações da extensão.
  def open_current_in_browser
    return run_command([:settings, "extensao"]) unless @app.extension_ready?
    url = active_tab&.left&.source.to_s
    @app.open_external(url) unless url.empty? || url == "about:blank"
  end

  # Só há o que abrir quando a página tem um iframe de conteúdo (detectado por iframe_watch.js).
  def open_iframe_in_browser(view = active_tab&.left)
    view or return
    view.execute_script("window.__sesuiteIframeWatch && window.__sesuiteIframeWatch.scan()")
    src = view.data[:iframe_src]
    @app.open_external(src) if src
  end

  def watch_iframes(view)
    return unless view.data[:role] == :left && view.source.match?(%r{\Ahttps?://}i) && !DocReader.viewer_page?(view.source)
    view.execute_script(IFRAME_WATCH_JS)
  end

  def iframe_changed(view, src)
    src = src.to_s
    view.data[:iframe_src] = src.match?(%r{\Ahttps?://}i) && src.length < 8192 ? src : nil
    sync_chrome if view == active_tab&.left
  end

  # ---------------------------------------------------------- mover abas entre janelas

  def detach_tab(id)
    idx = @tabs.index { |t| t.id == id } or return nil
    tab = @tabs.delete_at(idx)
    tab.left&.visible = false
    tab.secondary&.visible = false
    tab.right&.visible = false
    moving = [tab.left, tab.right, tab.secondary].compact
    temps = @temp_views.select { |v| moving.include?(v.data[:origin]) }
    @temp_views -= temps
    tab.instance_variable_set(:@temps, temps)
    @active_id = @tabs.empty? ? nil : @tabs[[idx, @tabs.size - 1].min].id if @active_id == id
    refresh_ui unless @tabs.empty?
    tab
  end

  def attach_tab(tab, index = nil)
    views = [tab.left, tab.right, tab.secondary].compact + Array(tab.instance_variable_get(:@temps))
    views.each do |v|
      v.parent_window = @hwnd
      v.data[:win] = self
    end
    @temp_views.concat(Array(tab.instance_variable_get(:@temps)))
    tab.instance_variable_set(:@temps, nil)
    index && index.between?(0, @tabs.size) ? @tabs.insert(index, tab) : @tabs << tab
    switch_tab(tab.id)
    Win32.call(:ShowWindow, @hwnd, Win32::SW_RESTORE) if Win32.call(:IsIconic, @hwnd) != 0
    Win32.call(:SetForegroundWindow, @hwnd)
    @app.broadcast
  end

  def transfer_tab(id, target, index = nil)
    tab = detach_tab(id) or return
    log("TABS", "--", "movendo aba \"#{tab.title}\" para outra janela (sem recarregar)")
    target.attach_tab(tab, index || target.tabs.size)
    close_window if @tabs.empty?
    @app.broadcast
  end

  def handle_tab_drag_end(msg)
    id = msg["id"]
    return unless @tabs.any? { |t| t.id == id }
    if msg["dock"]
      other = @app.other_window(self)
      transfer_tab(id, other) if other
      return
    end
    return unless msg["outside"]

    x, y = Win32.cursor_pos
    if (target = @app.window_tabbar_at(x, y, self))
      transfer_tab(id, target)
    elsif @tabs.size == 1 && @app.windows.size > 1
      transfer_tab(id, @app.other_window(self))
    elsif @tabs.size > 1
      tab = detach_tab(id)
      log("TABS", "--", "expandindo aba \"#{tab.title}\" em nova janela (sem recarregar)")
      @app.new_window(tab: tab, reader_on: @reader_on)
    end
  end

  # ---------------------------------------------------------- split

  def set_right_view(tab, view, url = nil, target: :right)
    old = tab[target]
    view.data[:role] = target
    view.data[:win] = self
    view.data.delete(:origin)
    @temp_views.delete(view)
    eff = url || view.source
    tab[target] = view
    tab[target == :secondary ? :secondary_url : :split_url] = eff
    tab.ratio = Settings.split_ratio_for(eff) if target == :right
    old.close if old && old != view
    log("SPLIT", "--", "painel #{target} -> #{eff.to_s[0, 120]}")
    refresh_ui
  end

  def open_url_in_split(tab, url, target: :right)
    return unless tab
    url = SuiteSite.resolve(url)
    tab[target == :secondary ? :secondary_url : :split_url] = url
    tab.ratio = Settings.split_ratio_for(url) if target == :right
    if tab[target] && !tab[target].closed?
      navigate_view(tab[target], url)
      refresh_ui
      return
    end
    @app.env.create_view(@hwnd) do |view|
      next view.close unless @tabs.include?(tab)
      setup_content_view(view, role: target)
      tab[target]&.close
      tab[target] = view
      navigate_view(view, url)
      refresh_ui
    end
  end

  def close_split(tab, target: :right)
    return unless tab && tab[target]
    log("SPLIT", "--", "fechando painel #{target}")
    old = tab[target]
    tab[target] = nil
    tab[target == :secondary ? :secondary_url : :split_url] = nil
    old.close
    refresh_ui
    tab.left&.focus
  end

  def promote_split(tab, target: :right)
    return unless tab && tab[target]
    view = tab[target]
    tab[target] = nil
    tab[target == :secondary ? :secondary_url : :split_url] = nil
    promote_to_tab(view)
    @app.broadcast
  end

  def show_split_favorites(msg)
    tab = active_tab or return
    menu = Win32.call(:CreatePopupMenu)
    actions = {}
    options = [["Favoritar página atual → split principal", :right, active_iframe_src || tab.left&.source],
               ["Favoritar página atual → split secundário", :secondary, active_iframe_src || tab.left&.source],
               ["Favoritar link do split principal", :right, tab.right&.source],
               ["Favoritar link do split secundário", :secondary, tab.secondary&.source]]
    options.each_with_index do |(label, target, url), index|
      flags = Win32::MF_STRING | (url && !DocReader.viewer_page?(url) ? 0 : Win32::MF_GRAYED)
      Win32.call(:AppendMenuW, menu, flags, index + 1, Win32.wstr(label))
      actions[index + 1] = [target, url]
    end
    Win32.call(:AppendMenuW, menu, Win32::MF_SEPARATOR, 0, 0)
    Win32.call(:AppendMenuW, menu, Win32::MF_STRING, 10, Win32.wstr("Configurar links e atalhos..."))
    ox, oy = Win32.client_origin_on_screen(@hwnd)
    id = Win32.popup_menu(menu, @hwnd, ox + (msg["x"].to_f * @scale).round, oy + (msg["y"].to_f * @scale).round)
    if id == 10
      @app.open_settings(owner: @hwnd, section: "atalhos")
    elsif (choice = actions[id])
      target, url = choice
      Settings.favorite_split(url, target)
      open_url_in_split(tab, url, target: target)
    end
  rescue ArgumentError => e
    Win32.message_box(e.message)
  ensure
    Win32.call(:DestroyMenu, menu) if menu
  end

  def set_split_ratio(ratio, final)
    tab = active_tab
    return unless tab&.right
    tab.ratio = ratio.to_f.clamp(0.15, 0.85)
    layout
    return unless final
    saved = Settings.save_split_ratio(tab.split_url || tab.right.source, tab.ratio)
    log("SPLIT", "--", "tamanho #{(tab.ratio * 100).round}% memorizado") if saved
    sync_chrome
  end

  # ---------------------------------------------------------- fechar

  def close_window
    return if @closing
    @closing = true
    @app.window_closing(self)
    views =[*@tabs.flat_map { |t| [t.left, t.right, t.secondary] }, *@temp_views, @chrome].compact
    @tabs.clear
    @temp_views.clear
    views.each(&:close)
    UI.unregister(@hwnd)
    Win32.call(:DestroyWindow, @hwnd)
    @app.window_closed(self)
  end

  # ---------------------------------------------------------- views de conteúdo

  def navigate_view(view, url)
    view.data[:programmatic] = true
    view.navigate(url)
  end

  def tab_of(view) = @tabs.find { |t| t.left == view || t.right == view || t.secondary == view }

  def setup_content_view(view, role:, origin: nil)
    view.data[:role] = role
    view.data[:win] = self
    view.data[:origin] = origin if origin
    view.configure
    view.zoom = CONTENT_ZOOM
    view.bounds = content_rect
    view.visible = false if role == :temp

    view.on_accelerator_key { |vk, kind, handled| handled.call if kind_down?(kind) && shortcut(vk) }

    view.on_navigation_starting do |uri, cancel, redirect:, **|
      view.data[:win].on_main_navigation_starting(view, uri, cancel, redirect)
    end
    view.on_navigation_starting(frame: true) do |uri, cancel, **|
      if Settings.external_scheme?(uri)
        cancel.call
        @app.handle_protocol(uri, view)
      end
    end
    view.on_source_changed { |url| view.data[:win].on_source_changed(view, url) }
    view.on_navigation_completed { |_ok| view.data[:win].on_navigation_completed(view) }
    view.on_title_changed { |t| view.data[:win].on_title_changed(view, t) }
    view.on_window_close_requested { UI.post { view.data[:win].on_close_requested(view) } }
    view.on_new_window_requested { |req| view.data[:win].on_new_window(view, req) }
    view.on_download_starting { |req| @app.handle_download(view.data[:win], req, view) }
    view.map_folder(DocReader::HOST, DocReader::ROOT) # leitor de documentos (https://leitor.sesuite-webviewer.example/)
    view.on_web_message do |msg|
      if msg.is_a?(Hash) && msg["type"] == "suite_setup" && view.source == SuiteSite::SETUP_URL
        if msg["action"] == "save"
          Thread.new do
            begin
              verified = SuiteSite.verify(msg["url"])
              UI.post do
                next if view.closed? || view.source != SuiteSite::SETUP_URL
                was_configured = SuiteSite.configured?
                response = SuiteSite.handle(msg, verified: verified)
                @app.on_site_configured&.call if !was_configured && SuiteSite.configured?
                view.post_json(response)
              end
            rescue StandardError => e
              UI.post { view.post_json(type: "suite_setup", ok: false, error: e.message) unless view.closed? }
            end
          end
        else
          view.post_json(SuiteSite.handle(msg))
        end
      elsif msg.is_a?(Hash) && msg["type"] == "extensions" && view.source == ExtensionSetup::URL
        @app.extension_setup.bridge = @app.session_bridge
        Thread.new do
          response = @app.extension_setup.handle(msg)
          UI.post { view.post_json(response) if !view.closed? && view.source == ExtensionSetup::URL }
        end
      elsif msg.is_a?(Hash) && msg["type"] == "suite_document_action" && Settings.origin_of(view.source) == SuiteSite.origin
        @app.document_action_started(view)
      elsif msg.is_a?(Hash) && msg["type"] == "leitor" && DocReader.viewer_page?(view.source)
        UI.post { @app.reader_message(msg, view) }
      elsif msg.is_a?(Hash) && msg["type"] == "sesuite_iframe" && view.data[:role] == :left
        view.data[:win].iframe_changed(view, msg["src"])
      elsif msg.is_a?(Hash) && msg["type"] == "sesuite_iframe_open" && view.data[:role] == :left
        UI.post { view.data[:win].open_iframe_in_browser(view) }
      end
    end
    view.on_permission_requested { |req| @app.handle_permission(view.data[:win], req) }
    view.on_process_failed { |kind| log("CRASH", "--", "processo do WebView2 falhou (tipo #{kind}) — F5 recarrega") }
  end

  def on_main_navigation_starting(view, uri, cancel, redirect)
    if Settings.external_scheme?(uri)
      cancel.call
      @app.handle_protocol(uri, view)
      return
    end
    view.data[:loading] = true
    view.data[:iframe_src] = nil
    sync_chrome

    case view.data[:role]
    when :temp
      route_temp(view, uri, :starting) if Settings.capture_path?(uri)
    when :left, :right, :secondary
      target = Settings.split_target(uri)
      if target && target != view.data[:role] && !view.data[:programmatic] && !redirect && (tab = tab_of(view))
        log("SPLIT", "--", "navegação interceptada para #{target} -> #{uri[0, 120]}")
        cancel.call
        view.data[:loading] = false
        UI.post { open_url_in_split(tab, uri, target: target) }
      end
    end
  end

  # Abre o leitor no painel direito da aba de onde veio o documento
  def open_reader(view, url)
    tab = (view && tab_of(view)) || active_tab or return
    open_url_in_split(tab, url)
  end

  # Move a própria view: mantém zoom, conteúdo e sessão até o leitor ser fechado.
  def move_reader(view, new_window: false, target: nil)
    tab = tab_of(view) or return
    if tab.right == view || tab.secondary == view
      role = tab.right == view ? :right : :secondary
      tab[role] = nil
      tab[role == :right ? :split_url : :secondary_url] = nil
      reader_tab = promote_to_tab(view)
    else
      reader_tab = tab
    end
    if new_window
      if target
        transfer_tab(reader_tab.id, target)
      else
        moving = detach_tab(reader_tab.id)
        @app.new_window(tab: moving, reader_on: @reader_on) do
          close_window if @tabs.empty?
        end
      end
    else
      switch_tab(reader_tab.id)
    end
    @app.broadcast
  end

  def on_source_changed(view, url)
    # leitor: saiu da página do documento (ou trocou de documento) -> checkin/limpeza
    prev = view.data[:reader_id]
    cur = DocReader.viewer_page?(url) ? DocReader.doc_id_of(url) : nil
    @app.reader_closed(prev) if prev && prev != cur
    view.data[:reader_id] = cur
    view.data[:on_close] = cur ? -> { @app.reader_closed(cur) } : nil

    case view.data[:role]
    when :temp then route_temp(view, url, :navigated)
    when :right, :secondary
      tab = tab_of(view)
      if tab && !Settings.blank_or_ignored?(url)
        tab[view.data[:role] == :secondary ? :secondary_url : :split_url] = url
        tab.ratio = Settings.split_ratio_for(url) if view.data[:role] == :right
        refresh_ui
      end
    end
  end

  def on_navigation_completed(view)
    view.data[:loading] = false
    view.data[:programmatic] = false
    view.zoom = CONTENT_ZOOM if (view.zoom - CONTENT_ZOOM).abs > 0.001
    route_temp(view, view.source, :completed) if view.data[:role] == :temp
    watch_iframes(view)
    @app.document_action_finished(self) if view.data[:action_popup] && !Settings.blank_or_ignored?(view.source)
    sync_chrome
  end

  def on_title_changed(view, title)
    tab = @tabs.find { |t| t.left == view }
    return unless tab && !tab.manual && !title.empty?
    tab.title = title[0, 30]
    tab.full_title = title
    sync_chrome
  end

  def on_close_requested(view)
    return if view.closed?
    @app.document_action_finished(self) if view.data[:action_popup]
    if view.data[:role] == :temp
      @temp_views.delete(view)
      view.close
    elsif (tab = @tabs.find { |t| t.right == view || t.secondary == view })
      close_split(tab, target: tab.secondary == view ? :secondary : :right)
    elsif (tab = @tabs.find { |t| t.left == view })
      close_tab(tab.id)
    end
  end

  # window.open / target=_blank: cria uma view oculta que hospeda o popup (mantém window.opener)
  # e depois decide: Capture Path -> painel direito da aba de origem; senão -> nova aba.
  def on_new_window(origin, req)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    uri = req.uri
    if Settings.external_scheme?(uri)
      req.handled!
      @app.handle_protocol(uri, origin)
      return
    end
    log("WIN", "--", "popup pedido -> #{uri[0, 120]}")
    complete = req.defer
    @app.env.create_view(@hwnd) do |view|
      win = origin.data[:win] || self
      win.adopt_temp(view, origin)
      complete.call(view)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      log("PERF", "--", "criação da view do popup: #{(elapsed * 1000).round} ms")
      win.route_temp(view, uri, :initial) if Settings.capture_path?(uri)
    end
  end

  def adopt_temp(view, origin)
    view.data[:action_popup] = true
    view.parent_window = @hwnd
    setup_content_view(view, role: :temp, origin: origin)
    @temp_views << view
  end

  def route_temp(view, url, trigger)
    return unless view.data[:role] == :temp && !view.closed?
    return if Settings.blank_or_ignored?(url)
    origin_tab = tab_of(view.data[:origin]) || active_tab

    if Settings.capture_path?(url)
      if origin_tab
        log("SPLIT", "--", "popup (#{trigger}) é Capture Path -> painel direito")
        set_right_view(origin_tab, view, url, target: Settings.split_target(url))
      else
        promote_to_tab(view)
      end
    elsif %i[navigated completed].include?(trigger)
      log("SPLIT", "--", "popup (#{trigger}) fora de Capture Paths -> nova aba")
      promote_to_tab(view)
    end
  end
end
