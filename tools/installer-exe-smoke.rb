require "tmpdir"
require "json"
require_relative "../lib/hidden_process"

metadata = JSON.parse(File.read(File.expand_path("../release.json", __dir__)))
exe = File.expand_path(ARGV.first || "../dist/release-#{metadata.fetch('version')}/SESuite-WebViewer-Setup.exe", __dir__)
raise "Gere a release primeiro." unless File.file?(exe)
Dir.mktmpdir("sesuite-setup-smoke") do |dir|
  # Destino propositalmente ocupado: exercita o bootstrap e a rejeicao, sem instalar.
  File.write(File.join(dir, "existing.txt"), "keep")
  result = HiddenProcess.start(exe, "--silent", "-InstallRoot", dir, wait: true)
  raise "O instalador deveria recusar uma pasta ocupada (saida #{result})." unless result == 1
  raise "O instalador alterou a pasta ocupada." unless Dir.children(dir) == ["existing.txt"]
  puts "Instalador EXE: bootstrap, PowerShell e rejeicao de destino ocupado validados."
end
