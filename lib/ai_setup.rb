require "json"
require "fileutils"
require "digest/sha2"
require "zlib"
require_relative "ai_bridge"
require_relative "mcp_server"

# Installation is user initiated. AI apps must still authorize/start the connection.
class AiSetup
  BEGIN_MARK = "# BEGIN SESUITE WEBVIEWER MCP"
  END_MARK = "# END SESUITE WEBVIEWER MCP"

  def initialize(server:, source:, config_path: nil)
    @server, @source = server, source
    @config_path = config_path || resolve_chatgpt_config_path
    @lock = Mutex.new
  end

  # Resolve ChatGPT/Codex config path with multiple fallbacks for Windows
  def resolve_chatgpt_config_path
    # 1. Explicit CODEX_HOME env var
    return File.join(ENV["CODEX_HOME"], "config.toml") if ENV["CODEX_HOME"] && !ENV["CODEX_HOME"].empty?

    # 2. Standard location ~/.codex/config.toml
    standard = File.join(Dir.home, ".codex", "config.toml")
    return standard if File.exist?(standard) || Dir.exist?(File.dirname(standard))

    # 3. Windows AppData fallback (some installations use this)
    appdata = ENV["APPDATA"] || File.join(Dir.home, "AppData", "Roaming")
    appdata_path = File.join(appdata, "Codex", "config.toml")
    return appdata_path if File.exist?(appdata_path) || Dir.exist?(File.dirname(appdata_path))

    # 4. LocalAppData fallback
    localappdata = ENV["LOCALAPPDATA"] || File.join(Dir.home, "AppData", "Local")
    local_path = File.join(localappdata, "Codex", "config.toml")
    return local_path if File.exist?(local_path) || Dir.exist?(File.dirname(local_path))

    # 5. Default to standard location (will be created)
    standard
  end

  def handle(message)
    @lock.synchronize do
      case message["action"]
      when "status"
        deploy_runtime if @launcher_update_pending
        status = @server.status
        if status[:clients].any? { |client| client[:id] == "openbot" && client[:configured] }
          status[:openbot_registration] = openbot_registration
        end
        { **status, launcher_update_pending: !!@launcher_update_pending, config_path: @config_path }
      when "connect"
        client = message["client"]
        raise "Aplicativo desconhecido." unless AiBridge::CLIENTS.include?(client)
        launcher = deploy_runtime
        if client == "chatgpt" && @launcher_update_pending
          raise "Feche o ChatGPT para concluir a atualização do iniciador e clique em Conectar novamente."
        end
        credential = @server.enroll(client)
        case client
        when "openbot"
          { **@server.status, openbot_registration: openbot_registration,
            message: "OpenBot preparado. Use os dados de cadastro abaixo e teste o servidor no OpenBot." }
        when "claude"
          path = bundle(File.join(@source, "vendor", "SESuiteMCPLauncher.exe"), credential)
          { **@server.status, path: path, message: "Pacote preparado. No Claude: Configurações → Aplicativo desktop → Extensões → Avançado → Instalar extensão. Selecione este arquivo e autorize a instalação." }
        else
          install_chatgpt(launcher, credential)
          restart_chatgpt_if_running
          { **@server.status, path: @config_path, message: "Conector configurado no #{@config_path}. O ChatGPT foi reiniciado automaticamente. Habilite 'SE Suite' nos servidores MCP nas configurações do ChatGPT. A conexão será confirmada quando o aplicativo iniciar o conector." }
        end
      when "disconnect"
        client = message["client"]
        raise "Aplicativo desconhecido." unless AiBridge::CLIENTS.include?(client)
        # Revoke first, including an already running host.
        @server.revoke(client)
        edit_chatgpt(nil) if client == "chatgpt"
        message = case client
                  when "openbot"
                    "Acesso do OpenBot revogado. Você pode desativar ou remover o cadastro no OpenBot."
                  when "claude"
                    "Acesso revogado. No Claude, você também pode remover a extensão nas configurações."
                  else
                    "Acesso revogado."
                  end
        { **@server.status, message: message }
      when "restart_chatgpt"
        restart_chatgpt_if_running
        { **@server.status, message: "ChatGPT reiniciado. Verifique a conexão nas configurações." }
      else raise "Operação desconhecida."
      end
    end
  end

  # Attempt to gracefully restart ChatGPT Desktop if running
  def restart_chatgpt_if_running
    return unless Gem.win_platform?
    begin
      # Find ChatGPT process (ChatGPT.exe or chatgpt.exe)
      require "win32/process" rescue nil
      require "win32ole" rescue nil
      
      wmi = WIN32OLE.connect("winmgmts://")
      processes = wmi.ExecQuery("SELECT ProcessId, Name, ExecutablePath FROM Win32_Process WHERE Name LIKE '%chatgpt%' OR Name LIKE '%ChatGPT%'")
      
      processes.each do |proc|
        begin
          # Try to get the main window and send WM_CLOSE
          pid = proc.ProcessId
          # Use taskkill for graceful shutdown
          system("taskkill /PID #{pid} /T >nul 2>&1")
          sleep 1
          # Restart if we can find the executable
          exe_path = proc.ExecutablePath
          if exe_path && File.exist?(exe_path)
            Process.detach(Process.spawn(exe_path))
          end
        rescue StandardError
          # Ignore individual process errors
        end
      end
    rescue StandardError
      # WMI not available or other error - silently continue
    end
  end

  # Runs after an app update/restart, only for users who already opted in.
  # No AI app configuration is created merely by launching the WebViewer.
  def refresh_installed
    @lock.synchronize do
      clients = AiBridge::CLIENTS.select { |client| File.file?(File.join(@server.root, "#{client}.json")) }
      return false if clients.empty?
      launcher = deploy_runtime
      if clients.include?("chatgpt") && File.file?(@config_path) && File.binread(@config_path).include?(BEGIN_MARK)
        install_chatgpt(launcher, File.join(@server.root, "chatgpt.json"))
      end
      true
    end
  end

  private

  def openbot_registration
    root = File.expand_path(@server.root).tr("/", "\\")
    {
      name: "SE Suite WebViewer",
      transport: "stdio",
      command: "#{root}\\SESuiteMCPLauncher.exe",
      args: ["--runtime", "#{root}\\runtime.json", "--credential", "#{root}\\openbot.json"],
      workingDirectory: root
    }
  end

  def deploy_runtime
    source = File.join(@source, "vendor", "SESuiteMCP.exe")
    bootstrap = File.join(@source, "vendor", "SESuiteMCPLauncher.exe")
    raise "O componente de IA não foi empacotado. Execute scripts/build-browser.ps1 para gerar esta versão." unless File.file?(source) && File.file?(bootstrap)
    destination = File.join(@server.root, "SESuiteMCP-#{Digest::SHA256.file(source).hexdigest[0, 16]}.exe")
    FileUtils.mkdir_p(@server.root)
    FileUtils.cp(source, destination) unless File.file?(destination) && Digest::SHA256.file(destination).hexdigest == Digest::SHA256.file(source).hexdigest
    AiBridge.atomic_json(File.join(@server.root, "runtime.json"), format: 1, host: destination,
      sha256: Digest::SHA256.file(source).hexdigest, version: SuiteMCP::VERSION)
    launcher = File.join(@server.root, "SESuiteMCPLauncher.exe")
    @launcher_update_pending = false
    if !File.file?(launcher) || Digest::SHA256.file(launcher).hexdigest != Digest::SHA256.file(bootstrap).hexdigest
      temporary = "#{launcher}.#{SecureRandom.hex(4)}.tmp"
      begin
        FileUtils.cp(bootstrap, temporary)
        File.rename(temporary, launcher)
      rescue Errno::EACCES, Errno::EPERM
        raise unless File.file?(launcher)
        @launcher_update_pending = true
      ensure
        File.delete(temporary) if File.file?(temporary)
      end
    end
    launcher
  end

  def install_chatgpt(launcher, credential)
    block = [BEGIN_MARK, "[mcp_servers.sesuite_webviewer]", "command = #{JSON.generate(launcher.tr('/', '\\'))}",
      "args = #{JSON.generate(['--runtime', File.join(@server.root, 'runtime.json').tr('/', '\\'), '--credential', credential.tr('/', '\\')])}", "enabled = true", "startup_timeout_sec = 30", "tool_timeout_sec = 180", END_MARK].join("\n")
    edit_chatgpt(block)
  end

  def edit_chatgpt(block)
    previous = File.file?(@config_path) ? File.binread(@config_path).force_encoding("UTF-8") : ""
    raise "O arquivo de configuração do ChatGPT não está em UTF-8." unless previous.valid_encoding?
    managed = /#{Regexp.escape(BEGIN_MARK)}\r?\n.*?#{Regexp.escape(END_MARK)}\r?\n?/m
    if previous.include?(BEGIN_MARK) != previous.include?(END_MARK) || previous.scan(BEGIN_MARK).size > 1
      raise "O bloco do SE Suite foi alterado no config.toml. Confira-o antes de conectar novamente."
    end
    remaining = previous.sub(managed, "")
    if block && remaining.match?(/^\s*\[\s*mcp_servers\.(?:sesuite_webviewer|"sesuite_webviewer"|'sesuite_webviewer')(?:\s*\]|\.)/)
      raise "Já existe uma configuração manual chamada sesuite_webviewer. Renomeie-a para usar a instalação automática."
    end
    return if !block && remaining == previous
    updated = remaining + (block ? "#{remaining.empty? || remaining.end_with?("\n") ? '' : "\n"}#{block}\n" : "")
    return if updated == previous
    FileUtils.mkdir_p(File.dirname(@config_path))
    if File.file?(@config_path)
      FileUtils.cp(@config_path, "#{@config_path}.sesuite-#{Time.now.strftime('%Y%m%d%H%M%S')}-#{SecureRandom.hex(3)}.bak")
    end
    temp = "#{@config_path}.sesuite-#{Process.pid}.tmp"
    File.open(temp, "wb", perm: 0o600) { |file| file.write(updated.encode("UTF-8")) }
    current = File.file?(@config_path) ? File.binread(@config_path) : ""
    raise "A configuração foi alterada por outro aplicativo. Tente novamente." unless current == previous.b
    File.rename(temp, @config_path)
  ensure
    File.delete(temp) if temp && File.exist?(temp)
  end

  def bundle(launcher, credential)
    manifest = { manifest_version: "0.3", name: "sesuite-webviewer", version: SuiteMCP::VERSION,
      display_name: "SE Suite WebViewer", description: "Busca e leitura na DC010 usando a sessão local do WebViewer.", author: { name: "SE Suite WebViewer" },
      server: { type: "binary", entry_point: "server/SESuiteMCPLauncher.exe", mcp_config: { command: "${__dirname}/server/SESuiteMCPLauncher.exe", args: ["--runtime", File.join(@server.root, "runtime.json").tr("/", "\\"), "--credential", credential.tr("/", "\\")] } },
      compatibility: { platforms: ["win32"] } }
    # This private local bundle contains a credential file PATH, never Suite tokens/cookies.
    files = { "manifest.json" => JSON.pretty_generate(manifest), "server/SESuiteMCPLauncher.exe" => File.binread(launcher) }
    path = File.join(@server.root, "SESuite-WebViewer.mcpb")
    bytes = +"".b
    central = +"".b
    files.each do |name, body|
      name, body = name.b, body.b
      crc = Zlib.crc32(body)
      central << [0x02014b50, 20, 20, 0x800, 0, 0, 0, crc, body.bytesize, body.bytesize, name.bytesize, 0, 0, 0, 0, 0, bytes.bytesize].pack("VvvvvvvVVVvvvvvVV") << name
      bytes << [0x04034b50, 20, 0x800, 0, 0, 0, crc, body.bytesize, body.bytesize, name.bytesize, 0].pack("VvvvvvVVVvv") << name << body
    end
    File.binwrite(path, bytes + central + [0x06054b50, 0, 0, files.size, files.size, central.bytesize, bytes.bytesize, 0].pack("VvvvvVVv"))
    path
  end
end
