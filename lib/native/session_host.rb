# Executável console usado pelo Native Messaging dos navegadores.
require_relative "../session_bridge"
exit if defined?(Ocran)
SessionBridge::NativeProtocol.run($stdin, $stdout, origin: ARGV.first, firefox_id: ARGV[1])
