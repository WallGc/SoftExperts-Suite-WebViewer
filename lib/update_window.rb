# Janela "Atualização": interface nativa Ruby com barra de progresso para substituir o script PowerShell.
require "json"
require_relative "win32"
require_relative "app_update"
require_relative "app_paths"

class UpdateWindow
  URL = "https://#{DocReader::HOST}/update.html"
  WIDTH = 560
  HEIGHT = 480

  attr_reader :hwnd, :view

  def initialize(app, owner: nil, auto_check: true, auto_install: false)
    @app = app
    @auto_check = auto_check
    @auto_install = auto_install
    @hwnd = UI.create_window(title: "Atualização do #{WINDOW_TITLE}",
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
        unless uri.start_with?(URL) || uri == "about:blank"
          cancel.call
          Win32.shell_open(uri) if uri.match?(%r{\Ahttps?://}i)
        end
      end
      view.navigate(URL)
      layout
      view.focus
    end
  end

  def closed? = !!@closed

  def show(auto_check: true, auto_install: false)
    Win32.call(:ShowWindow, @hwnd, Win32::SW_RESTORE) if Win32.call(:IsIconic, @hwnd) != 0
    Win32.call(:SetForegroundWindow, @hwnd)
    @view&.post_json(type: "update_request", action: auto_install ? "install" : "check") if auto_check || auto_install
  end

  def wndproc(msg, wp, lp)
    case msg
    when Win32::WM_SIZE then layout; 0
    when Win32::WM_MOVE, Win32::WM_MOVING then @view&.notify_parent_moved; nil
    when Win32::WM_SETFOCUS then @view&.focus; 0
    when Win32::WM_GETMINMAXINFO
      Fiddle::Pointer.new(lp)[24, 8] = [(500 * @scale).round, (400 * @scale).round].pack("l<2")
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
    @app.update_window_closed(self)
  end

  private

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
    flags = x ? 0x14 : 0x16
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
    when "update"
      Thread.new do
        begin
          result = handle_update(msg)
          reply(type: "update", request: msg["request"], ok: true, **result)
        rescue StandardError => e
          reply(type: "update", request: msg["request"], ok: false, error: e.message)
        end
      end
    end
  end

  def handle_update(msg)
    case msg["action"]
    when "ready"
      { state: AppUpdate.state, auto_check: @auto_check, auto_install: @auto_install }
    when "check"
      AppUpdate.start
      { state: AppUpdate.state }
    when "install"
      AppUpdate.start(interactive: true, install: true)
      { state: AppUpdate.state }
    when "close"
      UI.post { close }
      {}
    else
      raise ArgumentError, "Operação de atualização não reconhecida."
    end
  end
end
