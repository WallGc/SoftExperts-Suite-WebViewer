# Configuracao inicial nativa: nao carrega WebView2, abas, logs ou a ponte de sessao.
require_relative "hidden_process"
require_relative "win32"
require_relative "suite_site"

class InitialSetup
  CLASS_NAME = "SESuiteInitialSetup-#{Process.pid}"
  SAVE_ID, CANCEL_ID, INPUT_ID = 1, 2, 101
  VERIFY_DONE = Win32::WM_APP + 61
  REVEAL = Win32::WM_APP + 62
  REVEAL_AFTER = 3 # s: servidor lento/sem VPN, mostra que o app está verificando
  WS_CHILD_VISIBLE = 0x50000000
  WS_TABSTOP = 0x00010000
  GDI = Fiddle.dlopen("gdi32.dll")
  NATIVE = {
    GetDpiForSystem: Win32.fn(Win32::USER32, "GetDpiForSystem", [], Win32::I),
    AdjustWindowRectEx: Win32.fn(Win32::USER32, "AdjustWindowRectEx", [Win32::V, Win32::I, Win32::I, Win32::I], Win32::I),
    SystemParametersInfoW: Win32.fn(Win32::USER32, "SystemParametersInfoW", [Win32::I, Win32::I, Win32::V, Win32::I], Win32::I),
    IsDialogMessageW: Win32.fn(Win32::USER32, "IsDialogMessageW", [Win32::V, Win32::V], Win32::I),
    SetFocus: Win32.fn(Win32::USER32, "SetFocus", [Win32::V], Win32::V),
    UnregisterClassW: Win32.fn(Win32::USER32, "UnregisterClassW", [Win32::V, Win32::V], Win32::I),
    CreateSolidBrush: Win32.fn(GDI, "CreateSolidBrush", [Win32::I], Win32::V),
    DeleteObject: Win32.fn(GDI, "DeleteObject", [Win32::V], Win32::I),
    SetTextColor: Win32.fn(GDI, "SetTextColor", [Win32::V, Win32::I], Win32::I),
    SetBkColor: Win32.fn(GDI, "SetBkColor", [Win32::V, Win32::I], Win32::I),
    GetDC: Win32.fn(Win32::USER32, "GetDC", [Win32::V], Win32::V),
    ReleaseDC: Win32.fn(Win32::USER32, "ReleaseDC", [Win32::V, Win32::V], Win32::I),
    SelectObject: Win32.fn(GDI, "SelectObject", [Win32::V, Win32::V], Win32::V),
    GetTextMetricsW: Win32.fn(GDI, "GetTextMetricsW", [Win32::V, Win32::V], Win32::I),
    CreateFontW: Win32.fn(GDI, "CreateFontW", [Win32::I] * 13 + [Win32::V], Win32::V),
    DestroyIcon: Win32.fn(Win32::USER32, "DestroyIcon", [Win32::V], Win32::I),
    EnableWindow: Win32.fn(Win32::USER32, "EnableWindow", [Win32::V, Win32::I], Win32::I)
  }.freeze

  attr_reader :hwnd

  def self.run(icon_path:)
    new(icon_path: icon_path, auto_check: SuiteSite.configured?).show
  rescue StandardError => e
    Win32.message_box("Não foi possível abrir a configuração inicial: #{e.message}")
    false
  end

  # auto_check: endereço já salvo; verifica com a janela oculta e só a mostra se houver
  # erro ou demora, para não piscar a configuração a cada início.
  def initialize(icon_path:, auto_check: false, reveal_after: REVEAL_AFTER)
    @reveal_after = reveal_after
    @icon_path = icon_path
    @saved = false
    @auto_check = auto_check
    @results = Queue.new
    @fonts, @brushes, @controls = [], [], {}
  end

  def show
    Win32.call(:SetProcessDpiAwarenessContext, Win32::DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
    @scale = NATIVE[:GetDpiForSystem].call / 96.0
    @scale = 1.0 unless @scale.positive?
    dark = Win32.system_dark?
    @background = rgb(*(dark ? [25, 28, 33] : [246, 247, 249]))
    @foreground = rgb(*(dark ? [232, 235, 239] : [32, 35, 40]))
    @muted = rgb(*(dark ? [171, 180, 192] : [91, 101, 113]))
    @edit_background = rgb(*(dark ? [36, 40, 48] : [255, 255, 255]))
    @error_color = rgb(*(dark ? [255, 143, 132] : [176, 35, 25]))
    @background_brush = brush(@background)
    @edit_brush = brush(@edit_background)
    @font = font(15)
    @small_font = font(13)
    @heading_font = font(23, 700)
    @class_name = Win32.wstr(CLASS_NAME)
    @wndproc = Fiddle::Closure::BlockCaller.new(Win32::IP, [Win32::V, Win32::I, Win32::IP, Win32::IP]) do |hwnd, message, wp, lp|
      begin
        dispatch(hwnd, message & 0xFFFFFFFF, wp, lp)
      rescue StandardError => e
        @fatal_error = e
        Win32.call(:DestroyWindow, hwnd)
        0
      end
    end
    @icon = Win32.call(:LoadImageW, 0, Win32.wstr(@icon_path), Win32::IMAGE_ICON, 0, 0,
      Win32::LR_LOADFROMFILE | Win32::LR_DEFAULTSIZE)
    wc = Fiddle::Pointer.malloc(80, Fiddle::RUBY_FREE)
    wc[0, 80] = [80, 0x3, @wndproc.to_i, 0, 0, Win32.hinstance.to_i, @icon.to_i,
      Win32.call(:LoadCursorW, 0, Win32::IDC_ARROW).to_i, @background_brush.to_i, 0,
      Fiddle::Pointer[@class_name].to_i, @icon.to_i].pack("L<L<Q<l<l<Q<Q<Q<Q<Q<Q<Q<")
    raise "Não foi possível criar a janela." if Win32.call(:RegisterClassExW, wc).zero?
    @registered = true
    style, extended = 0x00CA0000, 0x00050000
    rect = [0, 0, px(640), px(350)].pack("l<4")
    NATIVE[:AdjustWindowRectEx].call(rect, style, 0, extended)
    left, top, right, bottom = rect.unpack("l<4")
    width, height = right - left, bottom - top
    work = "\0" * 16
    NATIVE[:SystemParametersInfoW].call(0x30, 0, work, 0)
    x1, y1, x2, y2 = work.unpack("l<4")
    @hwnd = Win32.call(:CreateWindowExW, extended, @class_name, Win32.wstr("Configurar SE Suite"), style,
      x1 + [(x2 - x1 - width) / 2, 0].max, y1 + [(y2 - y1 - height) / 2, 0].max,
      width, height, 0, 0, Win32.hinstance, 0).to_i
    raise "Não foi possível abrir a janela." if @hwnd.zero?
    Win32.title_bar_theme(@hwnd, dark)
    label("Conecte seu SE Suite", 28, 22, 584, 34, font: @heading_font)
    label("Informe o endereço do SE Suite 3.0.x da sua organização. A versão será verificada antes de abrir.", 28, 66, 584, 44, muted: true)
    @input_frame = control("STATIC", "", 28, 151, 584, 36, extended: 0x200)
    label("Endereço web do SE Suite", 28, 124, 584, 22)
    # O EDIT de uma linha alinha no topo; centralizamos sua linha dentro da borda.
    line_height = text_height
    input_y = px(151) + (px(36) - line_height) / 2
    @input = control("EDIT", "", 38, input_y / @scale, 564, line_height / @scale,
      id: INPUT_ID, style: WS_TABSTOP | 0x80)
    Win32.call(:SetWindowTextW, @input, Win32.wstr(SuiteSite.base_url.to_s))
    Win32.call(:SendMessageW, @input, 0x1501, 1, Fiddle::Pointer[Win32.wstr("https://suite.exemplo.com/softexpert")])
    Win32.call(:SendMessageW, @input, 0xD3, 3, 0)
    label("Você pode colar o link da página de login. Não inclua usuário ou senha.", 28, 196, 584, 34, muted: true, font: @small_font)
    @error_label = label(SuiteSite.error.to_s, 28, 233, 584, 40, font: @small_font)
    @save_button = control("BUTTON", "Verificar e abrir SE Suite", 28, 286, 244, 36, id: SAVE_ID, style: WS_TABSTOP | 1)
    control("BUTTON", "Cancelar", 504, 286, 108, 36, id: CANCEL_ID, style: WS_TABSTOP)
    reveal unless @auto_check
    @form_ready = true
    if @auto_check
      submit
      Thread.new do
        sleep @reveal_after
        Win32.call(:PostMessageW, @hwnd, REVEAL, 0, 0) unless @closed
      end
    end
    message = Fiddle::Pointer.malloc(48, Fiddle::RUBY_FREE)
    while Win32.call(:GetMessageW, message, 0, 0, 0).positive?
      next unless NATIVE[:IsDialogMessageW].call(@hwnd, message).zero?
      Win32.call(:TranslateMessage, message)
      Win32.call(:DispatchMessageW, message)
    end
    raise @fatal_error if @fatal_error
    @saved
  ensure
    NATIVE[:UnregisterClassW].call(@class_name, Win32.hinstance) if @registered
    @fonts.each { |handle| NATIVE[:DeleteObject].call(handle) }
    @brushes.each { |handle| NATIVE[:DeleteObject].call(handle) }
    NATIVE[:DestroyIcon].call(@icon) if @icon && @icon.to_i != 0
  end

  private

  def px(value) = (value * @scale).round
  def rgb(r, g, b) = r | (g << 8) | (b << 16)

  def brush(color)
    handle = NATIVE[:CreateSolidBrush].call(color)
    @brushes << handle
    handle
  end

  def font(size, weight = 400)
    handle = NATIVE[:CreateFontW].call(-px(size), 0, 0, 0, weight, 0, 0, 0, 1, 0, 0, 5, 0, Win32.wstr("Segoe UI"))
    @fonts << handle
    handle
  end

  def label(text, x, y, width, height, muted: false, font: @font)
    handle = control("STATIC", text, x, y, width, height, font: font)
    @controls[handle] = muted ? @muted : @foreground
    handle
  end

  def text_height
    dc = NATIVE[:GetDC].call(@hwnd)
    previous = NATIVE[:SelectObject].call(dc, @font)
    metrics = Fiddle::Pointer.malloc(60, Fiddle::RUBY_FREE)
    raise "Não foi possível medir a fonte." if NATIVE[:GetTextMetricsW].call(dc, metrics).zero?
    metrics[0, 4].unpack1("l<")
  ensure
    NATIVE[:SelectObject].call(dc, previous) if dc && previous
    NATIVE[:ReleaseDC].call(@hwnd, dc) if dc
  end

  def control(kind, text, x, y, width, height, id: 0, style: 0, extended: 0, font: @font)
    handle = Win32.call(:CreateWindowExW, extended, Win32.wstr(kind), Win32.wstr(text),
      WS_CHILD_VISIBLE | style, px(x), px(y), px(width), px(height), @hwnd, id, Win32.hinstance, 0).to_i
    raise "Não foi possível criar o campo de configuração." if handle.zero?
    Win32.call(:SendMessageW, handle, 0x30, font.to_i, 1)
    handle
  end

  def reveal
    return if @revealed || @closed
    @revealed = true
    Win32.call(:ShowWindow, @hwnd, Win32::SW_SHOWNORMAL)
    Win32.call(:SetForegroundWindow, @hwnd) if @auto_check
    NATIVE[:SetFocus].call(@input)
  end

  def submit
    return if @checking || @closed
    buffer = Fiddle::Pointer.malloc(8192, Fiddle::RUBY_FREE)
    Win32.call(:SendMessageW, @input, 0xD, 4096, buffer.to_i)
    candidate = SuiteSite.normalize(Win32.read_wstr(buffer))
    @checking = true
    @status_kind = :checking
    Win32.call(:SetWindowTextW, @error_label, Win32.wstr("Verificando a versão do SE Suite… Aguarde."))
    NATIVE[:EnableWindow].call(@save_button, 0)
    NATIVE[:EnableWindow].call(@input, 0)
    Thread.new do
      result = begin
        SuiteSite.verify(candidate)
      rescue StandardError
        SuiteCompatibility.result(candidate, "unavailable", nil)
      end
      @results << [candidate, result]
      Win32.call(:PostMessageW, @hwnd, VERIFY_DONE, 0, 0) unless @closed
    end
  rescue ArgumentError, SystemCallError => e
    @status_kind = :error
    Win32.call(:SetWindowTextW, @error_label, Win32.wstr(e.message))
    reveal
    NATIVE[:SetFocus].call(@input)
  end

  def verification_done
    return if @closed || @results.empty?
    candidate, result = @results.pop
    @checking = false
    if result[:compatible]
      SuiteSite.save(candidate, compatibility: result)
      @saved = true
      Win32.call(:DestroyWindow, @hwnd)
    else
      @status_kind = :error
      Win32.call(:SetWindowTextW, @error_label, Win32.wstr(result[:message]))
      NATIVE[:EnableWindow].call(@save_button, 1)
      NATIVE[:EnableWindow].call(@input, 1)
      reveal
      NATIVE[:SetFocus].call(@input)
    end
  rescue ArgumentError, SystemCallError => e
    @checking = false
    @status_kind = :error
    Win32.call(:SetWindowTextW, @error_label, Win32.wstr(e.message))
    NATIVE[:EnableWindow].call(@save_button, 1)
    NATIVE[:EnableWindow].call(@input, 1)
    reveal
  end

  def dispatch(hwnd, message, wp, lp)
    case message
    when VERIFY_DONE
      verification_done
      0
    when REVEAL
      reveal
      0
    when 0x111
      case wp & 0xFFFF
      when SAVE_ID then submit if (wp >> 16).zero?
      when CANCEL_ID then Win32.call(:DestroyWindow, hwnd)
      end
      0
    when 0x10
      Win32.call(:DestroyWindow, hwnd)
      0
    when 0x2
      @closed = true
      Win32.call(:PostQuitMessage, 0)
      0
    when 0x138, 0x133, 0x135
      text_color = lp.to_i == @error_label ? (@status_kind == :checking ? @muted : @error_color) : @controls.fetch(lp.to_i, @foreground)
      input_background = message == 0x133 || lp.to_i == @input_frame
      background = input_background ? @edit_background : @background
      NATIVE[:SetTextColor].call(wp, text_color)
      NATIVE[:SetBkColor].call(wp, background)
      (input_background ? @edit_brush : @background_brush).to_i
    else
      Win32.call(:DefWindowProcW, hwnd, message, wp, lp)
    end
  end
end
