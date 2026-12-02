# Pequeno instalador autoextraível: o usuário não precisa instalar Ruby.
require_relative "../lib/hidden_process"
exit if defined?(Ocran)
script = File.join(__dir__, "Install.ps1")
shell = File.join(ENV.fetch("WINDIR"), "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
interactive = !ARGV.delete("--silent")
options = interactive ? ["-Interactive"] : []
exit HiddenProcess.start(shell, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script,
  "-PackagePath", File.join(__dir__, "payload.zip"), *options, *ARGV,
  wait: true)
