# SE Suite WebViewer — versão Ruby (WebView2 do Windows, sem Chromium embutido).
#
#   ruby app.rb               (console aberto, log também na tela)
#   rubyw app.rb              (sem console)
#   ruby app.rb --trace-exe   (rastreia os .exe/urigeneric do SoftExpert: link .jnlp, argumentos,
#                              processos abertos; cópias em logs/urigeneric/ — ver lib/exe_trace.rb)
#   ruby app.rb --no-exec     (igual ao --trace-exe, mas NÃO executa o .exe: só baixa e analisa)
#
# As mesmas opções valem para o .exe gerado pelo build.ps1 e para "Trace EXE": true no config.json.
#
# Abas, split para Capture Paths, popups dentro do app (mantendo window.opener),
# menus/atalhos, protocolos externos, downloads .exe — igual ao app Node em /refactor.
# Tudo que o sistema faz é registrado em logs/sessao-*.log e .jsonl (via DevTools).

require "socket"

# Empacotado (build.ps1): o OCRAN não copia o fiddle.so-assembly.manifest, e sem ele o Windows
# recusa carregar o fiddle.so ("configuração lado a lado incorreta"). Recria antes do require.
if ENV["OCRAN_EXECUTABLE"]
  begin
    dir = Gem::Specification.find_by_name("fiddle").extension_dir
    manifest = File.join(dir, "fiddle.so-assembly.manifest")
    unless File.exist?(manifest)
      File.write(manifest, <<~XML)
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
          <assemblyIdentity type="win32" name="fiddle.so-assembly" version="1.0.0.0"></assemblyIdentity>
          <file name="libffi-8.dll"/>
        </assembly>
      XML
    end
  rescue StandardError, Gem::MissingSpecError
    nil
  end
end

require_relative "lib/app_paths"
require_relative "lib/suite_site"
require_relative "lib/initial_setup"
require_relative "lib/app_identity"

SRC_DIR  = __dir__
# Instalado: dados na raiz persistente; portatil: ao lado do exe.
BASE_DIR = AppPaths.base_dir(SRC_DIR)

# Antes de criar qualquer janela: agrupa as janelas com o atalho do menu Iniciar e com o
# ícone fixado na barra de tarefas (o mesmo ID é gravado no atalho pelo instalador).
AppIdentity.apply if !defined?(Ocran) && AppPaths.install_root

# Instância única: se o app já está aberto (ou na bandeja), só pede para ele mostrar a janela.
# Uma versão mais nova recém-instalada pede para a antiga se encerrar e segue no lugar dela.
unless defined?(Ocran)
  require_relative "lib/tray"
  exit 0 if Tray.forward_to_running(version: Tray.release_version(SRC_DIR),
                                    section: ARGV.include?("--extensions") ? "extensao" : nil)
end

# A primeira configuracao acontece antes de carregar o navegador e seus servicos.
unless defined?(Ocran)
  SuiteSite.load(BASE_DIR)
  exit 0 unless InitialSetup.run(icon_path: File.join(SRC_DIR, "icon.ico"))
end

require_relative "lib/browser"
require_relative "lib/cdp_logger"
require_relative "lib/session_bridge"
require_relative "lib/app_update"
require_relative "lib/update_window"
require_relative "lib/dc010_documents"
require_relative "lib/ai_setup"
require_relative "lib/tray"

# Durante o build (build.ps1) o OCRAN executa o script só para descobrir as bibliotecas usadas:
# carrega também as que o Ruby só puxaria sob demanda e sai sem abrir janela.
if defined?(Ocran)
  %w[zlib openssl stringio win32/registry].each { |lib| require lib rescue nil }
  exit
end

DATA_DIR = File.join(BASE_DIR, "browser_data")
CDP_WAIT = 10 # s: se o DevTools não conectar, abre a janela mesmo assim (sem log de rede)

def free_port
  s = TCPServer.new("127.0.0.1", 0)
  s.addr[1]
ensure
  s&.close
end

AppPaths.seed_config(SRC_DIR, BASE_DIR) if AppPaths.install_root
Settings.load([BASE_DIR, SRC_DIR])
Dir.mkdir(DATA_DIR) unless Dir.exist?(DATA_DIR)
Settings.load_split_sizes(File.join(DATA_DIR, "split_sizes.json"))
Settings.load_permissions(File.join(DATA_DIR, "permissions.json"))
Settings.load_prefs(File.join(DATA_DIR, "preferences.json"))

# Opção de rastreio dos lançadores .exe (urigeneric)
NO_EXEC   = ARGV.include?("--no-exec")
TRACE_EXE = NO_EXEC || ARGV.include?("--trace-exe") || Settings.config["Trace EXE"] == true

log = LogWriter.new(File.join(BASE_DIR, "logs"), console: Settings.debug?, files: Settings.log?)
COM.log = ->(msg) { log.line("COM", "--", msg) }

port = free_port
ENV["WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS"] = [
  "--remote-debugging-port=#{port}", # só 127.0.0.1 — usado pelo logger e para salvar cookies
  "--ignore-certificate-errors",     # certificados internos/autoassinados da intranet
  "--disable-popup-blocking",
  "--disk-cache-size=209715200"
].join(" ")

log.line("APP", "--", "iniciando #{WINDOW_TITLE} | Ruby #{RUBY_VERSION} | DevTools porta #{port}")
log.line("APP", "--", "config: #{Settings.config_source || 'padrão embutido'} | " \
                      "#{Settings.capture_paths.size} Capture Paths")
log.line("APP", "--", "ERRO no config.json: #{Settings.config_error}") if Settings.config_error
log.line("APP", "--", "log: #{log.text_path}") if log.text_path

hook_js = File.read(File.join(SRC_DIR, "lib", "hook.js"), encoding: "UTF-8")
chrome_html = File.read(File.join(SRC_DIR, "lib", "chrome.html"), encoding: "UTF-8")

UI.init(File.join(SRC_DIR, "icon.ico"), ->(msg) { log.line("UI", "--", msg) })

logger = nil
session_bridge = nil
ai_bridge = nil
save_cookies = lambda do
  logger&.persist_session_cookies(except_hosts: session_bridge&.connected? ? [SuiteSite.host] : [])
end
# wait_ready: a janela e a barra de abas abrem na hora (isso sobe o processo do navegador
# e a porta DevTools); o conteúdo da primeira aba espera o logger conectar, para o log
# pegar a navegação desde o início.
app = BrowserApp.new(log: log, chrome_html: chrome_html, wait_ready: true, on_quit: lambda {
  save_cookies.call rescue nil
})
start_bridge = lambda do
  if SuiteSite.configured? && Settings.config["Edge Session"] != false && !session_bridge
    begin
      session_bridge = SessionBridge::Server.new(store: SessionBridge::CdpStore.new(logger), log: log,
        on_sync: -> { UI.post { app.refresh_login_pages(SuiteSite.host) } }).start
      app.session_bridge = session_bridge
    rescue StandardError
      session_bridge&.stop
      session_bridge = nil
      log.line("SESSAO", "--", "integração com navegadores indisponível; verifique se outra versão do app está aberta")
    end
  end
end
app.on_site_configured = start_bridge
logger = CdpLogger.new(port: port, log: log, hook_js: hook_js, on_ready: lambda {
  Thread.new do
    restored = 10.times.any? { logger.restore_cookies || (sleep 0.15; false) }
    log.line("SESSAO", "--", "não foi possível restaurar a sessão da bandeja") unless restored
    start_bridge.call
    UI.post { app.mark_ready }
  end
})
cookies = ->(url) { logger.cookie_header(url) }
# --map-workflow: guarda em logs/mapa-wf022 as páginas que o conector lê, para ajustar o leitor.
workflow_map = if ARGV.include?("--map-workflow")
  map_dir = File.join(BASE_DIR, "logs", "mapa-wf022")
  lambda do |name, body|
    FileUtils.mkdir_p(map_dir)
    File.write(File.join(map_dir, "#{Time.now.strftime('%H%M%S%L')}-#{name}.html"), body, encoding: "UTF-8")
  end
end
app.ai_engine = DC010::Engine.new(origin: -> { SuiteSite.origin }, cookies: cookies,
  asset_prefix: -> { SuiteSite.compatibility&.dig(:asset_prefix) },
  session_cookies: -> { logger.session_cookie_header(SuiteSite.homepage) },
  documents: DC010::Documents.new(origin: -> { SuiteSite.origin }, cookies: cookies,
    log: ->(message) { log.line("IA-LEITOR", "--", message) }, capture: workflow_map))
logger.request_observer = ->(request) { app.ai_engine.observe(request) }
begin
  ai_bridge = AiBridge::Server.new(engine: app.ai_engine).start
  app.ai_bridge = ai_bridge
  app.ai_setup = AiSetup.new(server: ai_bridge, source: SRC_DIR)
rescue StandardError
  log.line("IA", "--", "Integração indisponível; verifique se outra instância do WebViewer está aberta.")
end

# Bandeja: fechar a última janela mantém só o conector de IA (o WebView2 é descarregado);
# clicar no ícone reabre a interface. "Sair" no menu do ícone encerra tudo.
tray = nil
app.keep_in_background = -> { !!ai_bridge && !!tray && Settings.pref("segundo_plano") != false }
app.before_last_close = lambda do
  save_cookies.call unless app.will_background?
  logger.snapshot_cookies
end
app.on_background = lambda do
  logger.pause
  OfficeConvert.stop_workers # Word/Excel do leitor também liberam a memória
  tray&.tooltip = "#{WINDOW_TITLE} — em segundo plano (conector de IA ativo)"
  unless Settings.pref("aviso_segundo_plano")
    tray&.balloon(WINDOW_TITLE, "Continua em segundo plano para manter o conector de IA. " \
                                "Clique no ícone para abrir ou use \"Sair\" no menu do ícone para encerrar.")
    Settings.save_pref("aviso_segundo_plano", true)
  end
end
app.on_restore = lambda do
  logger.resume
  tray&.tooltip = WINDOW_TITLE
end
begin
  tray = Tray::Icon.new(File.join(SRC_DIR, "icon.ico"),
    on_open: -> { app.restore },
    on_ai: -> { app.restore(section: "ia") },
    on_exit: -> { app.exit_app },
    on_instance: lambda { |section, version|
      if version > Tray.version_code(AppUpdate.running_version)
        log.line("APP", "--", "versão mais nova aberta: encerrando esta para dar lugar a ela")
        UI.post { app.exit_app }
        :exiting
      else
        UI.post { app.restore(section: section) }
        :shown
      end
    },
    log: ->(msg) { log.line("APP", "--", msg) })
rescue StandardError => e
  log.line("APP", "--", "bandeja indisponível: #{e.message}")
end

# Leitor de documentos no app (modo leitura) no lugar do .exe/Word/Excel — lib/doc_reader.rb
DocReader.setup(File.join(SRC_DIR, "lib", "viewer"))
# Modo Normal (aplicativo padrão: Word, Excel...) ou Fast (leitor do app); botão na 1ª linha / Ctrl+Alt+M
app.reader_on = Settings.pref("modo") == "Fast"
app.reader_cookies = ->(url) { logger.cookie_header(url) }
log.line("APP", "--", "modo de abertura de documentos: #{app.reader_on ? 'Fast (leitor do app)' : 'Normal (aplicativo padrão)'}")

if TRACE_EXE
  app.trace_exe = true
  app.no_exec = NO_EXEC
  app.trace_dir = File.join(BASE_DIR, "logs", "urigeneric")
  app.trace_cookies = ->(url) { logger.cookie_header(url) }
  log.line("APP", "--", "rastreio de .exe/urigeneric LIGADO#{NO_EXEC ? ' (sem executar o .exe)' : ''} — " \
                        "cópias em #{app.trace_dir}")
end

begin
  app.start(File.join(SRC_DIR, "vendor", "WebView2Loader.dll"), DATA_DIR) do
    logger.start
    Thread.new do
      begin
        app.ai_setup&.refresh_installed
      rescue StandardError
        log.line("IA", "--", "Não foi possível preparar a atualização do conector. Confira Integrações com IA nas configurações.")
      end
      app.extension_setup.refresh_installed.each { |error| log.line("EXTENSAO", "--", error) }
      AppUpdate.start if Settings.config["Check Updates"] != false && Settings.pref("check_updates") != false
    rescue StandardError => e
      log.line("UPDATE", "--", e.message)
    end
    app.new_window(url: SuiteSite.homepage) do |win|
      app.open_settings(owner: win.hwnd, section: "extensao") if SuiteSite.configured? && ARGV.include?("--extensions")
    end
    # Libera "Abrir no navegador" quando a extensão estiver configurada em algum navegador.
    app.start_extension_monitor
    # Monitor updates and broadcast to both settings and update windows
    AppUpdate.on_progress do |progress|
      UI.post do
        app.broadcast
        # Send to settings window
        view = app.settings_window&.view
        view.post_json(type: "update_status", update: AppUpdate.state) if view && !view.closed?
        # Send to update window
        view = app.update_window&.view
        view.post_json(type: "update_progress", progress: progress) if view && !view.closed?
      end
    end

    AppUpdate.monitor do
      UI.post do
        app.broadcast
        view = app.settings_window&.view
        view.post_json(type: "update_status", update: AppUpdate.state) if view && !view.closed?
        view = app.update_window&.view
        view.post_json(type: "update_status", update: AppUpdate.state) if view && !view.closed?
      end
    end
    Thread.new do
      sleep CDP_WAIT
      UI.post do
        unless app.ready?
          log.line("APP", "--", "DevTools não conectou em #{CDP_WAIT}s — seguindo sem log de rede")
          app.mark_ready
        end
      end
    end
  end
  UI.run
rescue Interrupt
  log.line("APP", "--", "encerrado pelo console (Ctrl+C)")
  save_cookies.call rescue nil
rescue Exception => e
  log.line("APP", "--", "ERRO fatal: #{e.class}: #{e.message}")
  log.detail(e.backtrace.first(8).join(" <- ")) if e.backtrace
  Win32.message_box("Erro ao iniciar: #{e.message}") rescue nil
  raise
ensure
  tray&.remove
  ai_bridge&.stop
  session_bridge&.stop
  logger&.stop
  log.line("APP", "--", "encerrado")
  log.close
end
