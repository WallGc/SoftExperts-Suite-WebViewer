# Bindings Win32 mínimos via Fiddle (stdlib). Tudo x64.
#
# Atenção a tipos: no Windows x64 `long` é 32 bits — por isso WPARAM/LPARAM/LRESULT
# usam TYPE_INTPTR_T e nunca TYPE_LONG.

require "fiddle"

module Win32
  V   = Fiddle::TYPE_VOIDP
  I   = Fiddle::TYPE_INT
  IP  = Fiddle::TYPE_INTPTR_T
  D   = Fiddle::TYPE_DOUBLE
  VD  = Fiddle::TYPE_VOID

  # Mensagens
  WM_DESTROY = 0x0002
  WM_MOVE = 0x0003
  WM_SIZE = 0x0005
  WM_ACTIVATE = 0x0006
  WM_SETFOCUS = 0x0007
  WM_CLOSE = 0x0010
  WM_GETMINMAXINFO = 0x0024
  WM_COMMAND = 0x0111
  WM_MOVING = 0x0216
  WM_DPICHANGED = 0x02E0
  WM_APP = 0x8000

  # Estilos / constantes
  WS_OVERLAPPEDWINDOW = 0x00CF0000
  WS_CLIPCHILDREN = 0x02000000
  CW_USEDEFAULT = -2_147_483_648
  HWND_MESSAGE = -3
  HWND_BOTTOM = 1
  SWP_NOSIZE = 0x1
  SWP_NOMOVE = 0x2
  SWP_NOACTIVATE = 0x10
  SW_SHOWNORMAL = 1
  SW_MAXIMIZE = 3
  SW_RESTORE = 9
  GW_CHILD = 5
  IDC_ARROW = 32_512
  IMAGE_ICON = 1
  LR_LOADFROMFILE = 0x10
  LR_DEFAULTSIZE = 0x40
  WM_SETICON = 0x0080
  MF_STRING = 0x0
  MF_ENABLED = 0x0
  MF_GRAYED = 0x1
  MF_BYCOMMAND = 0x0
  MF_POPUP = 0x10
  MF_SEPARATOR = 0x800
  VK_SHIFT = 0x10
  VK_CONTROL = 0x11
  VK_MENU = 0x12
  MB_ICONERROR = 0x10
  COINIT_APARTMENTTHREADED = 0x2
  DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4
  DWMWA_USE_IMMERSIVE_DARK_MODE = 20
  OFN_OVERWRITEPROMPT = 0x2
  OFN_NOCHANGEDIR = 0x8
  OFN_PATHMUSTEXIST = 0x800
  WM_SETTINGCHANGE = 0x001A
  TPM_NONOTIFY = 0x0080
  TPM_RETURNCMD = 0x0100
  HKEY_CURRENT_USER = 0x80000001
  RRF_RT_REG_DWORD = 0x10

  def self.lib(name) = Fiddle.dlopen(name)

  USER32   = lib("user32.dll")
  KERNEL32 = lib("kernel32.dll")
  SHELL32  = lib("shell32.dll")
  OLE32    = lib("ole32.dll")
  COMDLG32 = lib("comdlg32.dll")
  DWMAPI   = lib("dwmapi.dll")
  ADVAPI32 = lib("advapi32.dll")

  def self.fn(dll, name, args, ret) = Fiddle::Function.new(dll[name], args, ret)

  F = {
    RegisterClassExW: fn(USER32, "RegisterClassExW", [V], I),
    CreateWindowExW: fn(USER32, "CreateWindowExW", [I, V, V, I, I, I, I, I, IP, V, V, V], V),
    DefWindowProcW: fn(USER32, "DefWindowProcW", [V, I, IP, IP], IP),
    DestroyWindow: fn(USER32, "DestroyWindow", [V], I),
    ShowWindow: fn(USER32, "ShowWindow", [V, I], I),
    IsIconic: fn(USER32, "IsIconic", [V], I),
    SetForegroundWindow: fn(USER32, "SetForegroundWindow", [V], I),
    GetMessageW: fn(USER32, "GetMessageW", [V, V, I, I], I),
    TranslateMessage: fn(USER32, "TranslateMessage", [V], I),
    DispatchMessageW: fn(USER32, "DispatchMessageW", [V], IP),
    PostMessageW: fn(USER32, "PostMessageW", [V, I, IP, IP], I),
    PostQuitMessage: fn(USER32, "PostQuitMessage", [I], VD),
    GetClientRect: fn(USER32, "GetClientRect", [V, V], I),
    ClientToScreen: fn(USER32, "ClientToScreen", [V, V], I),
    GetCursorPos: fn(USER32, "GetCursorPos", [V], I),
    GetWindow: fn(USER32, "GetWindow", [V, I], V),
    SetWindowPos: fn(USER32, "SetWindowPos", [V, IP, I, I, I, I, I], I),
    SetWindowTextW: fn(USER32, "SetWindowTextW", [V, V], I),
    SendMessageW: fn(USER32, "SendMessageW", [V, I, IP, IP], IP),
    LoadCursorW: fn(USER32, "LoadCursorW", [V, IP], V),
    LoadImageW: fn(USER32, "LoadImageW", [V, V, I, I, I, I], V),
    CreateMenu: fn(USER32, "CreateMenu", [], V),
    CreatePopupMenu: fn(USER32, "CreatePopupMenu", [], V),
    DestroyMenu: fn(USER32, "DestroyMenu", [V], I),
    AppendMenuW: fn(USER32, "AppendMenuW", [V, I, IP, V], I),
    SetMenu: fn(USER32, "SetMenu", [V, V], I),
    CheckMenuItem: fn(USER32, "CheckMenuItem", [V, I, I], I),
    EnableMenuItem: fn(USER32, "EnableMenuItem", [V, I, I], I),
    GetWindowRect: fn(USER32, "GetWindowRect", [V, V], I),
    GetKeyState: fn(USER32, "GetKeyState", [I], I),
    GetDpiForWindow: fn(USER32, "GetDpiForWindow", [V], I),
    SetProcessDpiAwarenessContext: fn(USER32, "SetProcessDpiAwarenessContext", [IP], I),
    MessageBoxW: fn(USER32, "MessageBoxW", [V, V, V, I], I),
    GetModuleHandleW: fn(KERNEL32, "GetModuleHandleW", [V], V),
    LstrlenW: fn(KERNEL32, "lstrlenW", [V], I),
    ShellExecuteW: fn(SHELL32, "ShellExecuteW", [V, V, V, V, V, I], V),
    CoInitializeEx: fn(OLE32, "CoInitializeEx", [V, I], I),
    CoTaskMemFree: fn(OLE32, "CoTaskMemFree", [V], VD),
    GetSaveFileNameW: fn(COMDLG32, "GetSaveFileNameW", [V], I),
    DwmSetWindowAttribute: fn(DWMAPI, "DwmSetWindowAttribute", [V, I, V, I], I),
    TrackPopupMenuEx: fn(USER32, "TrackPopupMenuEx", [V, I, I, I, V, V], I),
    RegGetValueW: fn(ADVAPI32, "RegGetValueW", [IP, V, V, I, V, V, V], I),
    GetProcAddress: fn(KERNEL32, "GetProcAddress", [V, IP], V),
    # bandeja / instância única / memória em segundo plano
    Shell_NotifyIconW: fn(SHELL32, "Shell_NotifyIconW", [I, V], I),
    RegisterWindowMessageW: fn(USER32, "RegisterWindowMessageW", [V], I),
    GetSystemMetrics: fn(USER32, "GetSystemMetrics", [I], I),
    DestroyIcon: fn(USER32, "DestroyIcon", [V], I),
    FindWindowW: fn(USER32, "FindWindowW", [V, V], V),
    IsWindow: fn(USER32, "IsWindow", [V], I),
    GetWindowThreadProcessId: fn(USER32, "GetWindowThreadProcessId", [V, V], I),
    AllowSetForegroundWindow: fn(USER32, "AllowSetForegroundWindow", [I], I),
    SendMessageTimeoutW: fn(USER32, "SendMessageTimeoutW", [V, I, IP, IP, I, I, V], IP),
    SetMenuDefaultItem: fn(USER32, "SetMenuDefaultItem", [V, I, I], I),
    GetCurrentProcess: fn(KERNEL32, "GetCurrentProcess", [], V),
    SetProcessWorkingSetSize: fn(KERNEL32, "SetProcessWorkingSetSize", [V, IP, IP], I)
  }.freeze

  module_function

  def call(name, *args) = F.fetch(name).call(*args)

  # ---------------------------------------------------------------- strings

  def wstr(s) = "#{s}\0".encode(Encoding::UTF_16LE).b

  # Lê uma string UTF-16 terminada em \0 a partir de um endereço
  def read_wstr(addr)
    addr = addr.to_i
    return nil if addr.zero?
    len = call(:LstrlenW, addr)
    Fiddle::Pointer.new(addr)[0, len * 2].force_encoding(Encoding::UTF_16LE).encode(Encoding::UTF_8)
  end

  # Lê e libera (CoTaskMemFree) uma LPWSTR devolvida pelo COM
  def take_wstr(addr)
    s = read_wstr(addr)
    call(:CoTaskMemFree, addr) unless addr.to_i.zero?
    s
  end

  # ---------------------------------------------------------------- helpers

  def hinstance = @hinstance ||= call(:GetModuleHandleW, 0)

  def client_rect(hwnd)
    buf = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
    call(:GetClientRect, hwnd, buf)
    buf[0, 16].unpack("l<4") # left, top, right, bottom
  end

  def client_origin_on_screen(hwnd)
    pt = Fiddle::Pointer.malloc(8, Fiddle::RUBY_FREE)
    pt[0, 8] = [0, 0].pack("l<2")
    call(:ClientToScreen, hwnd, pt)
    pt[0, 8].unpack("l<2")
  end

  def cursor_pos
    pt = Fiddle::Pointer.malloc(8, Fiddle::RUBY_FREE)
    call(:GetCursorPos, pt)
    pt[0, 8].unpack("l<2")
  end

  def dpi_scale(hwnd)
    dpi = call(:GetDpiForWindow, hwnd)
    dpi.positive? ? dpi / 96.0 : 1.0
  end

  def key_down?(vk) = (call(:GetKeyState, vk) & 0x8000) != 0

  def shell_open(target)
    call(:ShellExecuteW, 0, wstr("open"), wstr(target), 0, 0, SW_SHOWNORMAL)
  end

  def message_box(text, title = "SE Suite WebViewer")
    call(:MessageBoxW, 0, wstr(text), wstr(title), MB_ICONERROR)
  end

  # Pergunta Sim/Não/Cancelar presa à janela `owner`. Retorna :yes, :no ou :cancel.
  def ask_yes_no_cancel(owner, text, title = "SE Suite WebViewer")
    flags = 0x03 | 0x20 | 0x10000 # MB_YESNOCANCEL | MB_ICONQUESTION | MB_SETFOREGROUND
    case call(:MessageBoxW, owner.to_i, wstr(text), wstr(title), flags)
    when 6 then :yes
    when 7 then :no
    else :cancel
    end
  end

  # ---------------------------------------------------------------- tema do Windows

  # true se o Windows está em modo escuro para apps (Configurações > Personalização > Cores)
  def system_dark?
    data = Fiddle::Pointer.malloc(4, Fiddle::RUBY_FREE)
    size = Fiddle::Pointer.malloc(4, Fiddle::RUBY_FREE)
    size[0, 4] = [4].pack("L<")
    rc = call(:RegGetValueW, HKEY_CURRENT_USER,
              wstr('Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'),
              wstr("AppsUseLightTheme"), RRF_RT_REG_DWORD, 0, data, size)
    rc.zero? && data[0, 4].unpack1("L<").zero?
  end

  def title_bar_theme(hwnd, dark)
    call(:DwmSetWindowAttribute, hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, [dark ? 1 : 0].pack("l<"), 4)
  end

  # Menus suspensos nativos seguem o tema do sistema. Usa as exportações por ordinal do
  # uxtheme.dll (SetPreferredAppMode=135, FlushMenuThemes=136), as mesmas usadas pelo
  # Explorer/Notepad; se não existirem (Windows antigo), os menus só ficam claros.
  def follow_system_menu_theme
    @ux ||= Fiddle.dlopen("uxtheme.dll")
    set_mode = call(:GetProcAddress, @ux.to_i, 135).to_i
    flush = call(:GetProcAddress, @ux.to_i, 136).to_i
    Fiddle::Function.new(set_mode, [I], I).call(1) unless set_mode.zero? # 1 = AllowDark (segue o sistema)
    Fiddle::Function.new(flush, [], VD).call unless flush.zero?
  rescue Fiddle::DLError
    nil
  end

  # Mostra um menu suspenso nativo na posição de tela (x, y) e devolve o id escolhido (0 = nenhum)
  def popup_menu(menu, hwnd, x, y)
    call(:SetForegroundWindow, hwnd)
    call(:TrackPopupMenuEx, menu, TPM_RETURNCMD | TPM_NONOTIFY, x, y, hwnd, 0)
  end

  # Diálogo nativo "Salvar Arquivo". Retorna o caminho escolhido ou nil.
  def save_file_dialog(owner, default_path, title = "Salvar Arquivo")
    max = 1024
    file_buf = Fiddle::Pointer.malloc(max * 2, Fiddle::RUBY_FREE)
    init = wstr(default_path.to_s.tr("/", "\\"))[0, (max - 1) * 2]
    file_buf[0, max * 2] = init.ljust(max * 2, "\0".b)
    filter = "Todos os arquivos\0*.*\0\0".encode(Encoding::UTF_16LE).b
    title_w = wstr(title)

    ofn = Fiddle::Pointer.malloc(152, Fiddle::RUBY_FREE)
    ofn[0, 152] = "\0".b * 152
    ofn[0, 4] = [152].pack("L<")
    ofn[8, 8] = [owner.to_i].pack("Q<")
    ofn[24, 8] = [Fiddle::Pointer[filter].to_i].pack("Q<")
    ofn[44, 4] = [1].pack("L<")
    ofn[48, 8] = [file_buf.to_i].pack("Q<")
    ofn[56, 4] = [max].pack("L<")
    ofn[88, 8] = [Fiddle::Pointer[title_w].to_i].pack("Q<")
    ofn[96, 4] = [OFN_OVERWRITEPROMPT | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR].pack("L<")
    ok = call(:GetSaveFileNameW, ofn)
    [filter, title_w] # mantém vivos até aqui
    ok.zero? ? nil : read_wstr(file_buf.to_i)
  end
end
