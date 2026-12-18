# STDIO executable launched by the AI app. stdout is exclusively MCP JSON-RPC.
require_relative "../mcp_server"
exit if defined?(Ocran)
credential = ARGV[ARGV.index("--credential").to_i + 1] if ARGV.include?("--credential")
exit 2 unless credential && File.file?(credential)
SuiteMCP.run($stdin, $stdout, client: AiBridge::Client.new(credential: credential))
