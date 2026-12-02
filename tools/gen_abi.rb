# Gera lib/wv2_abi.rb (índices de vtable + IIDs) a partir do WebView2.h oficial
# (pacote NuGet Microsoft.Web.WebView2). Uso:
#   ruby tools/gen_abi.rb caminho\WebView2.h
#
# Só as interfaces listadas em WANTED entram no arquivo gerado.

WANTED = %w[
  ICoreWebView2Environment ICoreWebView2Controller ICoreWebView2 ICoreWebView2_4 ICoreWebView2Settings
  ICoreWebView2NewWindowRequestedEventArgs ICoreWebView2Deferral
  ICoreWebView2WebMessageReceivedEventArgs ICoreWebView2NavigationStartingEventArgs
  ICoreWebView2NavigationCompletedEventArgs ICoreWebView2AcceleratorKeyPressedEventArgs
  ICoreWebView2DownloadStartingEventArgs ICoreWebView2DownloadOperation
  ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler
  ICoreWebView2CreateCoreWebView2ControllerCompletedHandler
  ICoreWebView2NewWindowRequestedEventHandler ICoreWebView2WebMessageReceivedEventHandler
  ICoreWebView2NavigationStartingEventHandler ICoreWebView2NavigationCompletedEventHandler
  ICoreWebView2SourceChangedEventHandler ICoreWebView2DocumentTitleChangedEventHandler
  ICoreWebView2WindowCloseRequestedEventHandler ICoreWebView2AcceleratorKeyPressedEventHandler
  ICoreWebView2DownloadStartingEventHandler ICoreWebView2StateChangedEventHandler
  ICoreWebView2ExecuteScriptCompletedHandler ICoreWebView2ProcessFailedEventHandler
  ICoreWebView2ProcessFailedEventArgs
  ICoreWebView2PermissionRequestedEventArgs ICoreWebView2PermissionRequestedEventHandler
  ICoreWebView2_3
].freeze

src = File.read(ARGV.fetch(0), encoding: "UTF-8")

iids = {}
src.scan(/const IID IID_(\w+)\s*=\s*\{(0x\h+),(0x\h+),(0x\h+),\{([^}]*)\}\}/) do |name, a, b, c, rest|
  bytes = rest.split(",").map { |x| Integer(x.strip) }
  iids[name] = format("%08x-%04x-%04x-%02x%02x-%s", Integer(a), Integer(b), Integer(c), bytes[0], bytes[1],
                      bytes[2..].map { |x| format("%02x", x) }.join)
end

vtbls = {}
src.scan(/typedef struct (\w+)Vtbl\s*\{\s*BEGIN_INTERFACE(.*?)END_INTERFACE/m) do |name, body|
  methods = body.scan(/STDMETHODCALLTYPE \*(\w+) \)/).flatten
  vtbls[name] = methods
end

missing = WANTED.reject { |w| vtbls[w] && iids[w] }
abort "faltando no header: #{missing.join(', ')}" unless missing.empty?

out = +"# GERADO por tools/gen_abi.rb a partir do WebView2.h oficial — não editar à mão.\n"
out << "module WV2ABI\n  VTBL = {\n"
WANTED.each do |w|
  out << "    #{w}: {\n"
  vtbls[w].each_with_index { |m, i| out << "      #{m}: #{i},\n" }
  out << "    },\n"
end
out << "  }.freeze\n\n  IID = {\n"
WANTED.each { |w| out << "    #{w}: \"#{iids[w]}\",\n" }
out << "  }.freeze\nend\n"

dest = File.expand_path("../lib/wv2_abi.rb", __dir__)
File.write(dest, out)
puts "ok: #{WANTED.size} interfaces -> #{dest}"
