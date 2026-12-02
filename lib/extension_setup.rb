# Instalação por usuário e diagnóstico, sem alterar perfis ou políticas dos navegadores.
require "json"
require "fileutils"
require "digest/sha2"
require "win32/registry"
require_relative "session_bridge"
require_relative "app_paths"

class ExtensionSetup
  URL = "https://leitor.sesuite-webviewer.example/extensions.html"
  BROWSERS = {
    "edge" => { label: "Microsoft Edge", url: "edge://extensions/", exe: "msedge.exe", dir: "Microsoft/Edge", profile: "Microsoft/Edge/User Data", registry: "Microsoft\\Edge" },
    "chrome" => { label: "Google Chrome", url: "chrome://extensions/", exe: "chrome.exe", dir: "Google/Chrome", profile: "Google/Chrome/User Data", registry: "Google\\Chrome" },
    "brave" => { label: "Brave", url: "brave://extensions/", exe: "brave.exe", dir: "BraveSoftware/Brave-Browser", profile: "BraveSoftware/Brave-Browser/User Data", registry: "BraveSoftware\\Brave-Browser" },
    "vivaldi" => { label: "Vivaldi", url: "vivaldi://extensions/", exe: "vivaldi.exe", dir: "Vivaldi", profile: "Vivaldi/User Data", registry: "Vivaldi" },
    "opera" => { label: "Opera", url: "opera://extensions/", exe: "opera.exe", dir: "Opera", profile: "Opera Software/Opera Stable", roaming: true, registry: "Opera Software" },
    "chromium" => { label: "Outros Chromium", url: "chrome://extensions/", exe: "chromium.exe", dir: "Chromium", profile: "Chromium/User Data", registry: "Chromium" },
    "firefox" => { label: "Mozilla Firefox", url: "about:debugging#/runtime/this-firefox", exe: "firefox.exe", dir: "Mozilla Firefox", profile: "Mozilla/Firefox/Profiles", roaming: true, registry: "Mozilla", firefox: true }
  }.freeze
  FILES = %w[background.js cookies.js popup.html popup.js browser-config.js icon.png].freeze
  attr_accessor :bridge

  def initialize(root:, target: nil)
    @root = root
    @target = target || File.join(ENV.fetch("LOCALAPPDATA"), "SESuiteWebViewer", "BrowserIntegration")
    @legacy_edge = !target && File.file?(File.join(ENV.fetch("LOCALAPPDATA"), "SESuiteWebViewer", "EdgeIntegration", "extensao", "manifest.json"))
    @cache = {}
    @install_lock = Mutex.new
  end

  def definition(id) = BROWSERS.fetch(id) { raise "Navegador não reconhecido." }
  def extension_dir(id)
    return File.join(ENV.fetch("LOCALAPPDATA"), "SESuiteWebViewer", "EdgeIntegration", "extensao") if id == "edge" && @legacy_edge
    File.join(@target, id, "extensao")
  end

  def registry_value(branch, path)
    branch.open(path) { |key| key[""] }
  rescue ::Win32::Registry::Error
    nil
  end

  def browser_executable(id)
    spec = definition(id)
    registry = "Software\\Microsoft\\Windows\\CurrentVersion\\App Paths\\#{spec[:exe]}"
    registered = [::Win32::Registry::HKEY_CURRENT_USER, ::Win32::Registry::HKEY_LOCAL_MACHINE].map { |branch| registry_value(branch, registry) }
    bases = [ENV["ProgramFiles"], ENV["ProgramFiles(x86)"], ENV["LOCALAPPDATA"]].compact
    paths = registered + bases.flat_map do |base|
      [File.join(base, spec[:dir], "Application", spec[:exe]), File.join(base, spec[:dir], spec[:exe]),
       File.join(base, "Programs", spec[:dir], spec[:exe]), File.join(base, "Programs", spec[:dir], "launcher.exe")]
    end
    paths.compact.map { |path| path.delete_prefix('"').delete_suffix('"') }.find { |path| File.file?(path) }
  end

  def profile_root(id)
    spec = definition(id)
    File.join(ENV.fetch(spec[:roaming] ? "APPDATA" : "LOCALAPPDATA"), spec[:profile])
  end

  def read_profile_metadata(id)
    spec = definition(id)
    root = profile_root(id)
    dirs = if spec[:firefox]
             Dir.glob(File.join(root, "*")).select { |path| File.directory?(path) }.first(16)
           else
             [root, File.join(root, "Default"), *Dir.glob(File.join(root, "Profile *"))].first(16)
           end
    found = []
    dirs.each do |dir|
      (spec[:firefox] ? %w[extensions.json] : ["Secure Preferences", "Preferences"]).each do |name|
        path = File.join(dir, name)
        next unless File.file?(path) && File.size(path) < 32 * 1024 * 1024
        begin
          data = JSON.parse(File.read(path, encoding: "UTF-8"))
          next unless data.is_a?(Hash)
          entry = if spec[:firefox]
                    Array(data["addons"]).find { |addon| addon["id"] == SessionBridge::FIREFOX_ID }
                  else
                    data.dig("extensions", "settings", SessionBridge::EXTENSION_ID)
                  end
          next unless entry
          enabled = if spec[:firefox]
                      entry["active"] == true && !entry["userDisabled"] && !entry["appDisabled"]
                    elsif entry.key?("state")
                      entry["state"] == 1
                    end
          found << { installed: true, enabled: enabled, version: entry["version"] || entry.dig("manifest", "version") }
        rescue JSON::ParserError, SystemCallError
          next
        end
      end
    end
    found.find { |entry| entry[:enabled] } || found.first
  end

  def metadata(id, refresh: false)
    cached = @cache[id]
    return cached[:value] if !refresh && cached && Time.now.to_f - cached[:time] < 15
    value = read_profile_metadata(id)
    @cache[id] = { time: Time.now.to_f, value: value }
    value
  end

  def host_ready?(id)
    spec = definition(id)
    value = registry_value(::Win32::Registry::HKEY_CURRENT_USER, "Software\\#{spec[:registry]}\\NativeMessagingHosts\\#{SessionBridge::NATIVE_NAME}")
    return false unless value && File.file?(value)
    manifest = JSON.parse(File.read(value))
    return false unless manifest.is_a?(Hash)
    allowed = spec[:firefox] ? manifest["allowed_extensions"] == [SessionBridge::FIREFOX_ID] : manifest["allowed_origins"] == ["chrome-extension://#{SessionBridge::EXTENSION_ID}/"]
    allowed && File.file?(manifest["path"].to_s)
  rescue JSON::ParserError, SystemCallError
    false
  end

  def status(refresh: false)
    live = @bridge ? @bridge.extension_status : []
    BROWSERS.map do |id, spec|
      recent = live.select { |entry| entry[:browser] == id && entry[:connected] }
      profile = metadata(id, refresh: refresh)
      state, label = if recent.any? { |entry| entry[:version] != SessionBridge::EXTENSION_VERSION }
                       ["update", "Atualização disponível"]
                     elsif recent.any? { |entry| entry[:enabled] && entry[:synced] }
                       ["connected", "Instalada e sincronizando"]
                     elsif recent.any? { |entry| !entry[:enabled] }
                       ["paused", "Instalada — sincronização pausada"]
                     elsif recent.any?
                       ["connected", "Instalada e conectada"]
                     elsif profile && profile[:version] && profile[:version] != SessionBridge::EXTENSION_VERSION
                       ["update", "Atualização disponível"]
                     elsif profile && profile[:enabled] == false
                       ["disabled", "Encontrada — desativada no navegador"]
                     elsif profile
                       ["installed", "Encontrada — aguardando conexão"]
                     else
                       ["unknown", "Instalação não confirmada"]
                     end
      { id: id, label: spec[:label], detected: !!(browser_executable(id) || File.directory?(profile_root(id))),
        state: state, status: label, host: !!host_ready?(id), path: extension_dir(id), url: spec[:url], firefox: !!spec[:firefox] }
    end
  end

  def install(id)
    raise "Esta instalação não permite gravações no registro. Native Messaging exige registro no usuário (HKCU)." unless AppPaths.registry_allowed?
    spec = definition(id)
    @install_lock.synchronize do
      source_host = [File.join(@root, "vendor", "SESuiteSessionHost.exe"),
        File.join(@root, "dist", "Integracao-Navegadores", "host", "SESuiteSessionHost.exe"),
        File.join(@root, "dist", "Integracao-Edge", "host", "SESuiteSessionHost.exe")].find { |path| File.file?(path) }
      raise "O componente de instalação não está neste pacote. Abra a versão atualizada do aplicativo." unless source_host
      folder = extension_dir(id)
      FileUtils.mkdir_p(folder)
      FILES.each do |file|
        next if file == "browser-config.js"
        FileUtils.cp(File.join(@root, "edge-extension", file), File.join(folder, file))
      end
      manifest_source = File.join(@root, spec[:firefox] ? "firefox-extension" : "edge-extension", "manifest.json")
      FileUtils.cp(manifest_source, File.join(folder, "manifest.json"))
      File.write(File.join(folder, "browser-config.js"), "globalThis.SESuiteBrowser = #{JSON.generate(id: id, label: spec[:label])};\n", encoding: "UTF-8")
      host_folder = File.join(@target, "host")
      FileUtils.mkdir_p(host_folder)
      host = File.join(host_folder, "SESuiteSessionHost-#{Digest::SHA256.file(source_host).hexdigest[0, 12]}.exe")
      FileUtils.cp(source_host, host) unless File.file?(host)
      manifest = { name: SessionBridge::NATIVE_NAME, description: "SE Suite WebViewer - sessao SoftExpert", path: host.tr("/", "\\"), type: "stdio" }
      if spec[:firefox]
        manifest[:allowed_extensions] = [SessionBridge::FIREFOX_ID]
      else
        manifest[:allowed_origins] = ["chrome-extension://#{SessionBridge::EXTENSION_ID}/"]
      end
      manifest_path = File.join(host_folder, "#{spec[:firefox] ? 'firefox' : 'chromium'}.json")
      File.write(manifest_path, JSON.pretty_generate(manifest), encoding: "UTF-8")
      registries = spec[:firefox] ? ["Mozilla"] : [spec[:registry], "Google\\Chrome", "Chromium"].uniq
      registries.each do |registry|
        register_host(registry, manifest_path)
      end
      @cache.delete(id)
      { path: folder, url: spec[:url], firefox: !!spec[:firefox], browser: id }
    end
  end

  def register_host(registry, manifest_path)
    ::Win32::Registry::HKEY_CURRENT_USER.create("Software\\#{registry}\\NativeMessagingHosts\\#{SessionBridge::NATIVE_NAME}") do |key|
      key.write_s("", manifest_path.tr("/", "\\"))
    end
  end

  # Mantém a mesma pasta que o usuário já confirmou no navegador.
  # Não instala nem ativa extensões novas sem a ação do usuário.
  def refresh_installed
    return [] unless AppPaths.registry_allowed?
    errors = []
    BROWSERS.each_key do |id|
      next unless File.file?(File.join(extension_dir(id), "manifest.json"))
      begin
        install(id)
      rescue StandardError => e
        errors << "#{id}: #{e.message}"
      end
    end
    errors
  end

  def open_browser(id)
    executable = browser_executable(id)
    raise "Abra seu navegador e acesse #{definition(id)[:url]}" unless executable
    Process.detach(Process.spawn(executable, definition(id)[:url]))
  end

  def open_folder(id)
    path = extension_dir(id)
    raise "Prepare a instalação primeiro." unless File.directory?(path)
    explorer = File.join(ENV.fetch("WINDIR"), "explorer.exe")
    Process.detach(Process.spawn(explorer, path.tr("/", "\\")))
  end

  def handle(message)
    action, id = message["action"], message["browser"].to_s
    result = case action
             when "status" then { browsers: status(refresh: message["refresh"] == true) }
             when "install" then { installed: install(id), browsers: status(refresh: true) }
             when "open_browser" then open_browser(id); {}
             when "open_folder" then open_folder(id); {}
             else raise "Operação não reconhecida."
             end
    { type: "extensions", request: message["request"], ok: true, **result }
  rescue StandardError => e
    { type: "extensions", request: message["request"], ok: false, error: e.message }
  end
end
