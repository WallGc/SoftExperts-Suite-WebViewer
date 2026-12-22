# Janela "Configurações": reúne endereço do SE Suite, extensão do navegador, modo de
# abertura de documentos, atualizações e manutenção numa janela própria (não numa aba).
require "json"
require_relative "win32"
require_relative "settings"
require_relative "suite_site"
require_relative "app_paths"
require_relative "app_update"
require_relative "doc_reader"

class SettingsWindow
  URL = "https://#{DocReader::HOST}/settings.html"
  SECTIONS = %w[geral atalhos extensao ia aplicativo].freeze
  WIDTH = 1035 # ~10% maior que a versão inicial (940)
  HEIGHT = 680

  attr_reader :hwnd, :view

  def initialize(app, owner: nil, section: nil)
    @app = app
    @section = SECTIONS.include?(section.to_s) ? section.to_s : "geral"
    @hwnd = UI.create_window(title: "Configurações — #{WINDOW_TITLE}",
                             style: Win32::WS_OVERLAPPEDWINDOW | Win32::WS_CLIPCHILDREN).to_i
    UI.register(@hwnd, self)
    @scale = Win32.dpi_scale(@hwnd)
    Win32.title_bar_theme(@hwnd, Win32.system_dark?)
    unless UI.icon.to_i.zero?
      Win32.call(:SendMessageW, @hwnd, Win32::WM_SETICON, 0, UI.icon.to_i)
      Win32.call(:SendMessageW, @hwnd, Win32::WM_SETICON, 1, UI.icon.to_i)
    end
    place(owner)
    Win32.call(:ShowWindow, @hwnd, Win32::SW_SHOWNORMAL)
    Win32.call(:SetForegroundWindow, @hwnd)
    app.env.create_view(@hwnd) do |view|
      if @closed
        view.close
        next
      end
      @view = view
      view.configure(devtools: false, context_menus: false, zoom_control: false, status_bar: false)
      view.map_folder(DocReader::HOST, DocReader::ROOT)
      view.on_web_message { |msg| on_message(msg) }
      view.on_navigation_starting do |uri, cancel, **|
        # A janela só exibe a própria página; links externos vão para o navegador padrão.
        unless uri.start_with?(URL) || uri == "about:blank"
          cancel.call
          Win32.shell_open(uri) if uri.match?(%r{\Ahttps?://}i)
        end
      end
      view.navigate("#{URL}##{@section}")
      layout
      view.focus
    end
  end

  # Traz a janela existente para frente e, se pedido, mostra uma seção específica.
  def show(section = nil)
    Win32.call(:ShowWindow, @hwnd, Win32::SW_RESTORE) if Win32.call(:IsIconic, @hwnd) != 0
    Win32.call(:SetForegroundWindow, @hwnd)
    @view&.post_json(type: "settings_section", section: section) if SECTIONS.include?(section.to_s)
  end

  def closed? = !!@closed

  def wndproc(msg, wp, lp)
    case msg
    when Win32::WM_SIZE then layout; 0
    when Win32::WM_MOVE, Win32::WM_MOVING then @view&.notify_parent_moved; nil
    when Win32::WM_SETFOCUS then @view&.focus; 0
    when Win32::WM_GETMINMAXINFO
      Fiddle::Pointer.new(lp)[24, 8] = [(720 * @scale).round, (520 * @scale).round].pack("l<2")
      0
    when Win32::WM_DPICHANGED
      @scale = ((wp >> 16) & 0xFFFF) / 96.0
      l, t, r, b = Fiddle::Pointer.new(lp)[0, 16].unpack("l<4")
      Win32.call(:SetWindowPos, @hwnd, 0, l, t, r - l, b - t, 0x14)
      layout
      0
    when Win32::WM_SETTINGCHANGE
      Win32.title_bar_theme(@hwnd, Win32.system_dark?) if !lp.zero? && Win32.read_wstr(lp) == "ImmersiveColorSet"
      nil
    when Win32::WM_CLOSE then close; 0
    end
  end

  def close
    return if @closed
    @closed = true
    @view&.close
    UI.unregister(@hwnd)
    Win32.call(:DestroyWindow, @hwnd)
    @app.settings_closed(self)
  end

  private

  # Centraliza sobre a janela de onde foi aberta.
  def place(owner)
    w = (WIDTH * @scale).round
    h = (HEIGHT * @scale).round
    x = y = nil
    if owner && !owner.zero?
      rect = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
      if Win32.call(:GetWindowRect, owner, rect) != 0
        l, t, r, b = rect[0, 16].unpack("l<4")
        x = l + [((r - l) - w) / 2, 0].max
        y = t + [((b - t) - h) / 2, 0].max
      end
    end
    flags = x ? 0x14 : 0x16 # SWP_NOZORDER|SWP_NOACTIVATE (+SWP_NOMOVE sem dona)
    Win32.call(:SetWindowPos, @hwnd, 0, x.to_i, y.to_i, w, h, flags)
  end

  def layout
    return unless @view
    _, _, w, h = Win32.client_rect(@hwnd)
    @view.bounds = [0, 0, w, h] if w.positive? && h.positive?
  end

  def reply(obj)
    UI.post { @view.post_json(obj) if @view && !@closed && !@view.closed? }
  end

  def on_message(msg)
    return unless msg.is_a?(Hash) && @view && @view.source.start_with?(URL)
    case msg["type"]
    when "ai"
      Thread.new do
        begin
          raise "A integração com IA está indisponível. Feche outras instâncias do WebViewer e tente novamente." unless @app.ai_setup
          result = if msg["action"] == "call"
                     @app.ai_engine.call(msg["tool"], msg.fetch("arguments", {}))
                   else
                     @app.ai_setup.handle(msg)
                   end
          reply(type: "ai", request: msg["request"], ok: true, result: result)
        rescue StandardError => e
          reply(type: "ai", request: msg["request"], ok: false, error: e.message)
        end
      end
    when "extensions"
      @app.extension_setup.bridge = @app.session_bridge
      Thread.new do
        response = @app.extension_setup.handle(msg)
        @app.update_extension_state(response[:browsers]) if response[:ok] && response[:browsers]
        reply(response)
      end
    when "settings"
      if msg["action"] == "save_site"
        Thread.new do
          begin
            verified = SuiteSite.verify(msg["url"])
            UI.post { settings_reply(msg, verified: verified) unless @closed }
          rescue StandardError => e
            reply(type: "settings", request: msg["request"], ok: false, error: e.message)
          end
        end
      else
        settings_reply(msg)
      end
    end
  end

  def settings_reply(msg, verified: nil)
    response = begin
      { type: "settings", request: msg["request"], ok: true, **handle(msg, verified: verified) }
    rescue StandardError => e
      { type: "settings", request: msg["request"], ok: false, error: e.message }
    end
    @view.post_json(response) unless @closed
  end

  def handle(msg, verified: nil)
    case msg["action"]
    when "status" then status
    when "save_site"
      was_configured = SuiteSite.configured?
      result = SuiteSite.handle({ "action" => "save", "url" => msg["url"] }, verified: verified)
      raise ArgumentError, result[:error] unless result[:ok]
      @app.on_site_configured&.call if !was_configured && SuiteSite.configured?
      # Primeira configuração: as abas que mostravam a tela de endereço vão para o SE Suite.
      @app.site_configured unless was_configured
      { restart: result[:restart], status: status, compatibility: result[:compatibility] }
    when "save_navigation"
      Settings.save_navigation(msg)
      @app.windows.each(&:build_menu)
      @app.broadcast
      { status: status }
    when "set_mode"
      @app.apply_reader_mode(msg["mode"] == "Fast")
      { status: status }
    when "set_check_updates"
      Settings.save_pref("check_updates", msg["value"] == true)
      { status: status }
    when "install_update"
      @app.open_update(owner: @hwnd, auto_check: false, auto_install: true)
      { started: true }
    when "check_updates_now"
      @app.open_update(owner: @hwnd, auto_check: true, auto_install: false)
      { started: true }
    when "open_update"
      @app.open_update(owner: @hwnd, auto_check: true, auto_install: false)
      { started: true }
    when "open_app_folder"
      folder = defined?(BASE_DIR) ? BASE_DIR : Dir.pwd
      Process.detach(Process.spawn(File.join(ENV.fetch("WINDIR"), "explorer.exe"), folder.tr("/", "\\")))
      {}
    when "clear_permissions"
      { cleared: Settings.clear_permissions }
    else
      raise ArgumentError, "Operação não reconhecida."
    end
  end

  def status
    root = AppPaths.install_root
    {
      update: AppUpdate.state,
      **Settings.navigation_settings,
      base_url: SuiteSite.base_url, site_error: SuiteSite.error,
      suite_compatibility: SuiteSite.compatibility,
      mode: @app.reader_on ? "Fast" : "Normal",
      check_updates: Settings.config["Check Updates"] != false && Settings.pref("check_updates") != false,
      check_updates_locked: Settings.config["Check Updates"] == false,
      installed: !root.nil?, version: self.class.app_version, folder: (defined?(BASE_DIR) ? BASE_DIR : Dir.pwd).tr("/", "\\"),
      extension_ready: @app.extension_ready?, registry_allowed: AppPaths.registry_allowed?
    }
  end

  def self.app_version
    root = AppPaths.install_root
    current = root && File.join(root, "current.txt")
    return File.read(current).strip if current && File.file?(current)
    release = File.expand_path("../release.json", __dir__)
    File.file?(release) ? JSON.parse(File.read(release))["version"] : nil
  rescue StandardError
    nil
  end
end
