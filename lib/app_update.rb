require "json"
require_relative "app_paths"
require_relative "hidden_process"

module AppUpdate
  SCRIPT = File.expand_path("../packaging/Update.ps1", __dir__)
  @guard = Mutex.new

  def self.running_version
    JSON.parse(File.read(File.expand_path("../release.json", __dir__)), encoding: "UTF-8")["version"]
  rescue StandardError
    nil
  end

  def self.version_parts(version)
    version.to_s.match?(/\A\d+\.\d+\.\d+\z/) ? version.split(".").map(&:to_i) : nil
  end

  # O status também é observado quando a atualização parte do atalho do Windows.
  def self.state
    root = AppPaths.install_root
    return { status: "unavailable", busy: false } unless root
    path = File.join(root, "update-status.json")
    data = File.file?(path) ? JSON.parse(File.read(path, encoding: "bom|utf-8"), symbolize_names: true) : {}
    data = {} unless data.is_a?(Hash)
    installed = File.read(File.join(root, "current.txt")).strip
    current = version_parts(running_version) || version_parts(installed)
    if current && (selected = version_parts(installed)) && (selected <=> current) == 1
      return { status: "ready", version: installed, busy: false }
    end
    version = version_parts(data[:version])
    status = data[:status].to_s
    status = "current" if version && current && (version <=> current) <= 0
    status = "error" if @error
    { status: @operation || status, version: version ? data[:version] : nil,
      error: @error || data[:error], busy: !!@operation || status == "downloading" }
  rescue StandardError
    { status: @operation || "idle", busy: !!@operation }
  end

  def self.changed = @on_change&.call

  def self.monitor(interval: 2, &on_change)
    return unless AppPaths.install_root
    @on_change = on_change
    Thread.new do
      previous = nil
      loop do
        current = state
        if current != previous
          previous = current
          changed
        end
        sleep interval
      end
    end
  end

  # Verificar nunca instala. A instalação exige -Install -Interactive e confirmação no atualizador.
  def self.start(interactive: false, install: false)
    root = AppPaths.install_root
    return false unless root && File.file?(SCRIPT)
    raise ArgumentError, "A instalação exige confirmação do usuário." if install && !interactive
    @guard.synchronize do
      return false if @operation
      @operation = install ? "installing" : "checking"
      @error = nil
    end
    changed
    Thread.new do
      begin
        args = [File.join(ENV.fetch("WINDIR"), "System32", "WindowsPowerShell", "v1.0", "powershell.exe"),
          "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", SCRIPT, "-InstallRoot", root]
        args << "-Interactive" if interactive
        args << "-Install" if install
        HiddenProcess.start(*args, wait: true)
      rescue StandardError => e
        @error = e.message
      ensure
        @guard.synchronize { @operation = nil }
        changed
      end
    end
    true
  end
end
