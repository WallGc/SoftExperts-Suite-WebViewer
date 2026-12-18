# Camada fina sobre o WebView2 (COM): um ambiente compartilhado e várias "views"
# (ICoreWebView2Controller + ICoreWebView2) dentro das janelas Win32 do app.

require "json"
require_relative "com"

module WebView2
  V = Fiddle::TYPE_VOIDP
  I = Fiddle::TYPE_INT
  D = Fiddle::TYPE_DOUBLE

  KEY_DOWN = 0
  SYSTEM_KEY_DOWN = 2
  DOWNLOAD_COMPLETED = 2

  class Environment
    attr_reader :ptr

    # Cria o ambiente (assíncrono). O bloco recebe o Environment quando pronto.
    # on_error: ->(mensagem) em vez de exceção (usado ao recriar o ambiente depois do segundo plano).
    def self.create(loader_dll, user_data_dir, on_error: nil, &on_ready)
      lib = Fiddle.dlopen(loader_dll)
      create_fn = Fiddle::Function.new(lib["CreateCoreWebView2EnvironmentWithOptions"], [V, V, V, V], I)
      handler = nil
      handler = COM::Callback.new(:ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler, [I, V]) do |hr, env|
        (@pending ||= []).delete(handler)
        if hr.negative?
          message = format("criação do ambiente WebView2 falhou: 0x%08X", hr & 0xFFFFFFFF)
          next on_error.call(message) if on_error
          raise COM::Error, message
        end
        COM.add_ref(env)
        on_ready.call(new(env.to_i))
      end
      (@pending ||= []) << handler # mantém o callback vivo até o WebView2 chamar
      hr = create_fn.call(0, Win32.wstr(user_data_dir), 0, handler.to_i)
      return unless hr.negative?
      @pending.delete(handler)
      message = format("CreateCoreWebView2EnvironmentWithOptions: 0x%08X", hr & 0xFFFFFFFF)
      on_error ? on_error.call(message) : raise(COM::Error, message)
    end

    def release
      COM.release(@ptr)
      @ptr = 0
    end

    def initialize(ptr)
      @ptr = ptr
    end

    def browser_version = COM.get_wstr(@ptr, :ICoreWebView2Environment, :get_BrowserVersionString)

    # Cria uma view filha de `hwnd` (assíncrono). Bloco recebe a View.
    def create_view(hwnd, &on_ready)
      handler = COM::Callback.new(:ICoreWebView2CreateCoreWebView2ControllerCompletedHandler, [I, V]) do |hr, ctrl|
        if hr.negative?
          COM.log(format("ERRO criando WebView2: 0x%08X", hr & 0xFFFFFFFF))
          next
        end
        COM.add_ref(ctrl)
        on_ready.call(View.new(ctrl.to_i))
      end
      COM.call(@ptr, :ICoreWebView2Environment, :CreateCoreWebView2Controller, [V, V], hwnd.to_i, handler.to_i)
    end
  end

  class View
    attr_reader :controller, :core
    attr_accessor :data # estado do app (Hash livre)

    def initialize(controller)
      @controller = controller
      @core = COM.get_ptr(controller, :ICoreWebView2Controller, :get_CoreWebView2)
      @data = {}
      @closed = false
    end

    def closed? = @closed

    # ---------------------------------------------------------- controller

    def visible=(flag)
      return if @closed
      COM.call(@controller, :ICoreWebView2Controller, :put_IsVisible, [I], flag ? 1 : 0)
    end

    def bounds=(rect) # [left, top, right, bottom] em pixels físicos
      return if @closed
      COM.call(@controller, :ICoreWebView2Controller, :put_Bounds, [V], rect.pack("l<4"))
    end

    def bounds
      rect = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
      COM.call(@controller, :ICoreWebView2Controller, :get_Bounds, [V], rect)
      rect[0, 16].unpack("l<4")
    end

    def zoom
      out = COM.out_buf
      COM.call(@controller, :ICoreWebView2Controller, :get_ZoomFactor, [V], out)
      out[0, 8].unpack1("E")
    end

    def zoom=(factor)
      return if @closed
      COM.call(@controller, :ICoreWebView2Controller, :put_ZoomFactor, [D], factor.to_f)
    end

    def focus
      return if @closed
      COM.call(@controller, :ICoreWebView2Controller, :MoveFocus, [I], 0, soft: true)
    end

    def parent_window=(hwnd)
      COM.call(@controller, :ICoreWebView2Controller, :put_ParentWindow, [V], hwnd.to_i)
    end

    def notify_parent_moved
      return if @closed
      COM.call(@controller, :ICoreWebView2Controller, :NotifyParentWindowPositionChanged, soft: true)
    end

    def close
      return if @closed
      @closed = true
      (@data[:on_close]&.call rescue nil) # ex.: limpeza do leitor de documentos
      COM.call(@controller, :ICoreWebView2Controller, :Close, soft: true)
      COM.release(@core)
      COM.release(@controller)
    end

    # ---------------------------------------------------------- core

    def navigate(url)
      return if @closed
      COM.call(@core, :ICoreWebView2, :Navigate, [V], Win32.wstr(url), soft: true)
    end

    def navigate_to_string(html)
      COM.call(@core, :ICoreWebView2, :NavigateToString, [V], Win32.wstr(html))
    end

    def reload = @closed ? nil : COM.call(@core, :ICoreWebView2, :Reload, soft: true)
    def source = @closed ? "" : COM.get_wstr(@core, :ICoreWebView2, :get_Source).to_s
    def title = @closed ? "" : COM.get_wstr(@core, :ICoreWebView2, :get_DocumentTitle).to_s

    def post_json(obj)
      return if @closed
      COM.call(@core, :ICoreWebView2, :PostWebMessageAsJson, [V], Win32.wstr(JSON.generate(obj)), soft: true)
    end

    # Executa JS; o bloco (opcional) recebe o resultado já decodificado de JSON.
    def execute_script(js, &done)
      return if @closed
      handler = COM::Callback.new(:ICoreWebView2ExecuteScriptCompletedHandler, [I, V]) do |hr, json_ptr|
        next unless done
        json = Win32.read_wstr(json_ptr)
        done.call(hr.negative? || json.nil? ? nil : JSON.parse(json, quirks_mode: true))
      end
      COM.call(@core, :ICoreWebView2, :ExecuteScript, [V, V], Win32.wstr(js), handler.to_i, soft: true)
    end

    # Serve a pasta local `folder` em https://<host>/ dentro desta view (ICoreWebView2_3)
    def map_folder(host, folder)
      core3 = COM.query_interface(@core, :ICoreWebView2_3)
      return false if core3.zero?
      begin
        COM.call(core3, :ICoreWebView2_3, :SetVirtualHostNameToFolderMapping, [V, V, I],
                 Win32.wstr(host), Win32.wstr(folder.tr("/", "\\")), 1, soft: true) >= 0
      ensure
        COM.release(core3)
      end
    end

    def configure(devtools: true, context_menus: true, zoom_control: true, status_bar: true)
      s = COM.get_ptr(@core, :ICoreWebView2, :get_Settings)
      COM.call(s, :ICoreWebView2Settings, :put_AreDevToolsEnabled, [I], devtools ? 1 : 0)
      COM.call(s, :ICoreWebView2Settings, :put_AreDefaultContextMenusEnabled, [I], context_menus ? 1 : 0)
      COM.call(s, :ICoreWebView2Settings, :put_IsZoomControlEnabled, [I], zoom_control ? 1 : 0)
      COM.call(s, :ICoreWebView2Settings, :put_IsStatusBarEnabled, [I], status_bar ? 1 : 0)
      COM.release(s)
    end

    # ---------------------------------------------------------- eventos
    # Cada on_* registra um handler; os blocos recebem dados já extraídos.

    def on_navigation_starting(frame: false, &blk)
      method = frame ? :add_FrameNavigationStarting : :add_NavigationStarting
      register(:ICoreWebView2, method, :ICoreWebView2NavigationStartingEventHandler) do |_sender, args|
        uri = COM.get_wstr(args, :ICoreWebView2NavigationStartingEventArgs, :get_Uri).to_s
        user = COM.get_int(args, :ICoreWebView2NavigationStartingEventArgs, :get_IsUserInitiated) != 0
        redirect = COM.get_int(args, :ICoreWebView2NavigationStartingEventArgs, :get_IsRedirected) != 0
        cancel = -> { COM.call(args, :ICoreWebView2NavigationStartingEventArgs, :put_Cancel, [I], 1) }
        blk.call(uri, cancel, user: user, redirect: redirect)
      end
    end

    def on_navigation_completed(&blk)
      register(:ICoreWebView2, :add_NavigationCompleted, :ICoreWebView2NavigationCompletedEventHandler) do |_s, args|
        ok = COM.get_int(args, :ICoreWebView2NavigationCompletedEventArgs, :get_IsSuccess) != 0
        blk.call(ok)
      end
    end

    def on_source_changed(&blk)
      register(:ICoreWebView2, :add_SourceChanged, :ICoreWebView2SourceChangedEventHandler) { |_s, _a| blk.call(source) }
    end

    def on_title_changed(&blk)
      register(:ICoreWebView2, :add_DocumentTitleChanged, :ICoreWebView2DocumentTitleChangedEventHandler) do |_s, _a|
        blk.call(title)
      end
    end

    def on_window_close_requested(&blk)
      register(:ICoreWebView2, :add_WindowCloseRequested, :ICoreWebView2WindowCloseRequestedEventHandler) do |_s, _a|
        blk.call
      end
    end

    def on_process_failed(&blk)
      register(:ICoreWebView2, :add_ProcessFailed, :ICoreWebView2ProcessFailedEventHandler) do |_s, args|
        blk.call(COM.get_int(args, :ICoreWebView2ProcessFailedEventArgs, :get_ProcessFailedKind))
      end
    end

    def on_web_message(&blk)
      register(:ICoreWebView2, :add_WebMessageReceived, :ICoreWebView2WebMessageReceivedEventHandler) do |_s, args|
        json = COM.get_wstr(args, :ICoreWebView2WebMessageReceivedEventArgs, :get_WebMessageAsJson)
        blk.call(JSON.parse(json)) if json
      end
    end

    # bloco recebe um NewWindowRequest (ver abaixo)
    def on_new_window_requested(&blk)
      register(:ICoreWebView2, :add_NewWindowRequested, :ICoreWebView2NewWindowRequestedEventHandler) do |_s, args|
        blk.call(NewWindowRequest.new(args))
      end
    end

    # bloco recebe (vk, kind, handled_proc)
    def on_accelerator_key(&blk)
      handler = COM::Callback.event(:ICoreWebView2AcceleratorKeyPressedEventHandler) do |_s, args|
        kind = COM.get_int(args, :ICoreWebView2AcceleratorKeyPressedEventArgs, :get_KeyEventKind)
        vk = COM.get_int(args, :ICoreWebView2AcceleratorKeyPressedEventArgs, :get_VirtualKey)
        handled = -> { COM.call(args, :ICoreWebView2AcceleratorKeyPressedEventArgs, :put_Handled, [I], 1) }
        blk.call(vk, kind, handled)
      end
      COM.call(@controller, :ICoreWebView2Controller, :add_AcceleratorKeyPressed, [V, V], handler.to_i, COM.out_buf)
    end

    # bloco recebe um DownloadRequest (ver abaixo)
    def on_download_starting(&blk)
      core4 = COM.query_interface(@core, :ICoreWebView2_4)
      return false if core4.zero?
      handler = COM::Callback.event(:ICoreWebView2DownloadStartingEventHandler) do |_s, args|
        blk.call(DownloadRequest.new(args))
      end
      COM.call(core4, :ICoreWebView2_4, :add_DownloadStarting, [V, V], handler.to_i, COM.out_buf)
      true
    end

    # bloco recebe um PermissionRequest (ver abaixo). Vale também para iframes da página.
    def on_permission_requested(&blk)
      register(:ICoreWebView2, :add_PermissionRequested, :ICoreWebView2PermissionRequestedEventHandler) do |_s, args|
        blk.call(PermissionRequest.new(args))
      end
    end

    private

    def register(iface, method, handler_iface, &blk)
      handler = COM::Callback.event(handler_iface, &blk)
      COM.call(@core, iface, method, [V, V], handler.to_i, COM.out_buf)
    end
  end

  # Pedido de nova janela (window.open / target=_blank). Pode ser adiado (deferral)
  # enquanto criamos a view que vai hospedar o popup — isso preserva window.opener.
  class NewWindowRequest
    A = :ICoreWebView2NewWindowRequestedEventArgs

    def initialize(args)
      @args = args.to_i
      @uri = COM.get_wstr(@args, A, :get_Uri).to_s
      @user = COM.get_int(@args, A, :get_IsUserInitiated) != 0
    end

    attr_reader :uri

    def user_initiated? = @user

    def handled! = COM.call(@args, A, :put_Handled, [I], 1)

    # Adia a resposta: devolve um proc que recebe a View (ou nil para negar).
    def defer
      COM.add_ref(@args)
      deferral = COM.get_ptr(@args, A, :GetDeferral)
      lambda do |view|
        begin
          if view
            COM.call(@args, A, :put_NewWindow, [V], view.core)
          end
          COM.call(@args, A, :put_Handled, [I], 1)
        ensure
          COM.call(deferral, :ICoreWebView2Deferral, :Complete, soft: true)
          COM.release(deferral)
          COM.release(@args)
        end
      end
    end
  end

  # Pedido de permissão do site (localização, câmera, notificações...).
  class PermissionRequest
    A = :ICoreWebView2PermissionRequestedEventArgs
    ALLOW = 1
    DENY = 2
    KINDS = {
      0 => ["desconhecida", "Usar um recurso desconhecido"], 1 => ["microfone", "Usar o microfone"],
      2 => ["camera", "Usar a câmera"], 3 => ["localizacao", "Saber sua localização"],
      4 => ["notificacoes", "Mostrar notificações"], 5 => ["sensores", "Usar sensores de movimento"],
      6 => ["area-transferencia", "Ler a área de transferência"],
      7 => ["downloads-multiplos", "Baixar vários arquivos automaticamente"],
      8 => ["arquivos", "Ler e gravar arquivos"], 9 => ["autoplay", "Reproduzir mídia automaticamente"],
      10 => ["fontes-locais", "Usar as fontes instaladas"], 11 => ["midi", "Controlar dispositivos MIDI"],
      12 => ["janelas", "Gerenciar janelas nas telas"], 13 => ["armazenamento", "Usar armazenamento persistente"]
    }.freeze

    def initialize(args)
      @args = args.to_i
      @uri = COM.get_wstr(@args, A, :get_Uri).to_s
      @kind = COM.get_int(@args, A, :get_PermissionKind)
      @user = COM.get_int(@args, A, :get_IsUserInitiated) != 0
    end

    attr_reader :uri, :kind

    def user_initiated? = @user
    def kind_name = (KINDS[@kind] || ["tipo-#{@kind}"])[0]
    def kind_text = (KINDS[@kind] || [nil, "Permissão tipo #{@kind}"])[1]

    def allow! = COM.call(@args, A, :put_State, [I], ALLOW)
    def deny! = COM.call(@args, A, :put_State, [I], DENY)

    # Adia a resposta (para mostrar um diálogo): devolve um proc que finaliza.
    def defer
      COM.add_ref(@args)
      deferral = COM.get_ptr(@args, A, :GetDeferral)
      lambda do
        COM.call(deferral, :ICoreWebView2Deferral, :Complete, soft: true)
        COM.release(deferral)
        COM.release(@args)
      end
    end
  end

  class DownloadRequest
    A = :ICoreWebView2DownloadStartingEventArgs
    O = :ICoreWebView2DownloadOperation

    def initialize(args)
      @args = args.to_i
      @op = COM.get_ptr(@args, A, :get_DownloadOperation)
      @uri = COM.get_wstr(@op, O, :get_Uri).to_s
      @default_path = COM.get_wstr(@args, A, :get_ResultFilePath).to_s
    end

    attr_reader :uri, :default_path

    def mime_type = COM.get_wstr(@op, O, :get_MimeType).to_s
    def content_disposition = COM.get_wstr(@op, O, :get_ContentDisposition).to_s

    def total_bytes
      out = COM.out_buf
      COM.call(@op, O, :get_TotalBytesToReceive, [V], out, soft: true)
      out[0, 8].unpack1("q<")
    end

    def filename = File.basename(@default_path.tr("\\", "/"))

    def defer
      COM.add_ref(@args)
      deferral = COM.get_ptr(@args, A, :GetDeferral)
      lambda do
        COM.call(deferral, :ICoreWebView2Deferral, :Complete, soft: true)
        COM.release(deferral)
        COM.release(@args)
      end
    end

    def path=(p)
      COM.call(@args, A, :put_ResultFilePath, [V], Win32.wstr(p.tr("/", "\\")))
    end
    def handled! = COM.call(@args, A, :put_Handled, [I], 1)
    def cancel! = COM.call(@args, A, :put_Cancel, [I], 1)

    # bloco chamado quando o download termina com sucesso, recebe o caminho final
    def on_completed(&blk)
      op = @op
      handler = COM::Callback.event(:ICoreWebView2StateChangedEventHandler) do |_sender, _a|
        state = COM.get_int(op, O, :get_State)
        blk.call(COM.get_wstr(op, O, :get_ResultFilePath).to_s, state == DOWNLOAD_COMPLETED) if state != 0
      end
      COM.call(@op, O, :add_StateChanged, [V, V], handler.to_i, COM.out_buf)
    end
  end
end
