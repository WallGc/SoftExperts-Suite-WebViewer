# Ícone na área de notificação (bandeja) e instância única.
#
# Fechar a última janela não encerra o app: o WebView2 é descarregado (é ele que consome a
# memória) e fica só o processo com o conector de IA. Clicar no ícone reabre a interface.
# Uma segunda execução do app (atalho, menu Iniciar) apenas pede à instância que já está
# rodando para mostrar a janela; se for uma versão mais nova, a antiga se encerra para ela.
require "json"
require_relative "win32"

module Tray
  CLASS_NAME = "SESuiteWebViewerWindow" # mesma classe de UI (lib/browser.rb)
  TITLE = "SESuiteWebViewer.Tray"
  WM_TRAY = Win32::WM_APP + 2     # eventos do ícone
  WM_INSTANCE = Win32::WM_APP + 3 # outra execução do app pediu para mostrar a janela
  REPLY_SHOWN = 1
  REPLY_EXITING = 2

  NIM_ADD, NIM_MODIFY, NIM_DELETE = 0, 1, 2
  NIF_MESSAGE, NIF_ICON, NIF_TIP, NIF_INFO = 0x1, 0x2, 0x4, 0x10
  NIIF_INFO, NIIF_RESPECT_QUIET_TIME = 0x1, 0x80
  DATA_SIZE = 976 # NOTIFYICONDATAW x64
  WM_LBUTTONUP, WM_RBUTTONUP, WM_CONTEXTMENU = 0x0202, 0x0205, 0x007B
  SM_CXSMICON, SM_CYSMICON = 49, 50
  CMD_OPEN, CMD_AI, CMD_EXIT = 1, 2, 3

  def self.version_code(version)
    parts = version.to_s.match?(/\A\d+\.\d+\.\d+\z/) ? version.split(".").map(&:to_i) : [0, 0, 0]
    (parts[0] * 1_000_000) + (parts[1] * 1_000) + parts[2]
  end

  def self.release_version(dir)
    JSON.parse(File.read(File.join(dir, "release.json"), encoding: "UTF-8"))["version"]
  rescue StandardError
    nil
  end

  # Chamado bem no início (antes de abrir qualquer janela). true = a instância que já roda
  # assumiu o pedido e esta deve sair. Se ela se encerrar para dar lugar a uma versão mais
  # nova, espera ela terminar e devolve false (esta continua normalmente).
  def self.forward_to_running(version:, section: nil)
    hwnd = Win32.call(:FindWindowW, Win32.wstr(CLASS_NAME), Win32.wstr(TITLE)).to_i
    return false if hwnd.zero?
    pid = Fiddle::Pointer.malloc(4, Fiddle::RUBY_FREE)
    Win32.call(:GetWindowThreadProcessId, hwnd, pid)
    Win32.call(:AllowSetForegroundWindow, pid[0, 4].unpack1("L<"))
    result = Fiddle::Pointer.malloc(8, Fiddle::RUBY_FREE)
    result[0, 8] = [0].pack("Q<")
    wparam = section == "extensao" ? 1 : 0
    sent = Win32.call(:SendMessageTimeoutW, hwnd, WM_INSTANCE, wparam, version_code(version), 0x2, 5000, result)
    return false if sent.zero? # instância travada/encerrando: segue como se não houvesse
    return true unless result[0, 8].unpack1("Q<") == REPLY_EXITING
    deadline = Time.now + 20
    sleep 0.2 while Win32.call(:IsWindow, hwnd) != 0 && Time.now < deadline
    sleep 1 # o processo antigo ainda libera a porta do conector e a pasta do WebView2
    false
  end

  class Icon
    # on_open: -> abrir a interface | on_ai: -> abrir Integrações com IA | on_exit: -> encerrar tudo
    # on_instance: ->(section, version_code) { :shown | :exiting }
    def initialize(icon_path, on_open:, on_ai:, on_exit:, on_instance:, log: nil)
      @on_open, @on_ai, @on_exit, @on_instance, @log = on_open, on_ai, on_exit, on_instance, log
      @hwnd = UI.create_window(title: TITLE, style: 0).to_i # nunca é mostrada
      UI.register(@hwnd, self)
      @taskbar_created = Win32.call(:RegisterWindowMessageW, Win32.wstr("TaskbarCreated")) & 0xFFFFFFFF
      size = [Win32.call(:GetSystemMetrics, SM_CXSMICON), Win32.call(:GetSystemMetrics, SM_CYSMICON)]
      @icon = File.exist?(icon_path) ? Win32.call(:LoadImageW, 0, Win32.wstr(icon_path), Win32::IMAGE_ICON,
                                                  size[0], size[1], Win32::LR_LOADFROMFILE).to_i : 0
      @icon = UI.icon.to_i if @icon.zero?
      @tip = WINDOW_TITLE
      @added = notify(NIM_ADD, NIF_MESSAGE | NIF_ICON | NIF_TIP)
      @log&.call("ícone na bandeja indisponível") unless @added
    end

    attr_reader :hwnd

    def tooltip=(text)
      @tip = text
      notify(NIM_MODIFY, NIF_TIP) if @added
    end

    def balloon(title, text)
      notify(NIM_MODIFY, NIF_INFO, info: text, info_title: title) if @added
    end

    def remove
      notify(NIM_DELETE, 0) if @added
      @added = false
    end

    def wndproc(msg, wp, lp)
      case msg
      when WM_TRAY
        case lp & 0xFFFF
        when WM_LBUTTONUP then @on_open.call
        when WM_RBUTTONUP, WM_CONTEXTMENU then show_menu
        end
        0
      when WM_INSTANCE
        section = wp == 1 ? "extensao" : nil
        @on_instance.call(section, lp) == :exiting ? REPLY_EXITING : REPLY_SHOWN
      when @taskbar_created
        # o Explorer reiniciou: o ícone precisa ser recriado
        @added = notify(NIM_ADD, NIF_MESSAGE | NIF_ICON | NIF_TIP)
        0
      end
    end

    private

    def show_menu
      menu = Win32.call(:CreatePopupMenu)
      Win32.call(:AppendMenuW, menu, Win32::MF_STRING, CMD_OPEN, Win32.wstr("Abrir SE Suite WebViewer"))
      Win32.call(:AppendMenuW, menu, Win32::MF_STRING, CMD_AI, Win32.wstr("Integrações com IA..."))
      Win32.call(:AppendMenuW, menu, Win32::MF_SEPARATOR, 0, 0)
      Win32.call(:AppendMenuW, menu, Win32::MF_STRING, CMD_EXIT, Win32.wstr("Sair"))
      Win32.call(:SetMenuDefaultItem, menu, CMD_OPEN, 0)
      x, y = Win32.cursor_pos
      cmd = Win32.popup_menu(menu, @hwnd, x, y)
      Win32.call(:DestroyMenu, menu)
      Win32.call(:PostMessageW, @hwnd, 0, 0, 0) # WM_NULL: o menu fecha direito ao clicar fora
      case cmd
      when CMD_OPEN then @on_open.call
      when CMD_AI then @on_ai.call
      when CMD_EXIT then @on_exit.call
      end
    end

    def notify(action, flags, info: nil, info_title: nil)
      data = "\0".b * DATA_SIZE
      data[0, 4] = [DATA_SIZE].pack("L<")
      data[8, 8] = [@hwnd].pack("Q<")
      data[16, 4] = [1].pack("L<")
      data[20, 4] = [flags].pack("L<")
      data[24, 4] = [WM_TRAY].pack("L<")
      data[32, 8] = [@icon].pack("Q<")
      put(data, 40, @tip, 128)
      if info
        put(data, 304, info, 256)
        put(data, 820, info_title.to_s, 64)
        data[948, 4] = [NIIF_INFO | NIIF_RESPECT_QUIET_TIME].pack("L<")
      end
      Win32.call(:Shell_NotifyIconW, action, data) != 0
    end

    def put(buffer, offset, text, chars)
      raw = text.to_s[0, chars - 1].encode(Encoding::UTF_16LE).b
      buffer[offset, raw.bytesize] = raw
    end
  end
end
