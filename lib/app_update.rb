require_relative "app_paths"
require_relative "hidden_process"

module AppUpdate
  def self.start(interactive: false)
    root = AppPaths.install_root
    return false unless root
    script = File.join(root, "versions", File.read(File.join(root, "current.txt")).strip, "packaging", "Update.ps1")
    args = [File.join(ENV.fetch("WINDIR"), "System32", "WindowsPowerShell", "v1.0", "powershell.exe"),
      "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script, "-InstallRoot", root]
    args << "-Interactive" if interactive
    HiddenProcess.start(*args)
    true
  end
end
