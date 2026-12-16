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

# A primeira configuracao acontece antes de carregar o navegador e seus servicos.
unless defined?(Ocran)
  SuiteSite.load(BASE_DIR)
  exit 0 unless InitialSetup.run(icon_path: File.join(SRC_DIR, "icon.ico"))
end

require_relative "lib/browser"
require_relative "lib/cdp_logger"
require_relative "lib/session_bridge"
require_relative "lib/app_update"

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
  start_bridge.call
  UI.post { app.mark_ready }
})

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
    AppUpdate.monitor do
      UI.post do
        app.broadcast
        view = app.settings_window&.view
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
  session_bridge&.stop
  logger&.stop
  log.line("APP", "--", "encerrado")
  log.close
end
