# Local authenticated RPC. It exposes only engine operations, never cookies or arbitrary HTTP.
require "socket"
require "json"
require "securerandom"
require "digest/sha2"
require "fileutils"
require "timeout"

module AiBridge
  MAX_MESSAGE = 1024 * 1024
  TOOLS = %w[verificar_sessao pesquisar_documentos pesquisar_workflows pesquisar_usuarios listar_modelos_workflow ler_formulario_workflow ler_anexo_workflow listar_arquivos ler_arquivo baixar_arquivo].freeze
  CLIENTS = %w[claude chatgpt openbot].freeze
  def self.root = File.join(ENV.fetch("LOCALAPPDATA", Dir.home), "SESuiteWebViewer", "AI")

  def self.atomic_json(path, value)
    FileUtils.mkdir_p(File.dirname(path))
    temp = "#{path}.#{Process.pid}.#{SecureRandom.hex(4)}.tmp"
    File.write(temp, JSON.pretty_generate(value), perm: 0o600, encoding: "UTF-8")
    File.rename(temp, path)
  ensure
    File.delete(temp) if temp && File.exist?(temp)
  end

  class Server
    attr_reader :root
    def initialize(engine:, root: AiBridge.root)
      @engine, @root = engine, root
      @lock, @connections, @threads, @presence = Mutex.new, [], [], {}
      @instance = SecureRandom.hex(16)
    end

    def start
      FileUtils.mkdir_p(@root)
      @file_lock = File.open(File.join(@root, "service.lock"), "a+b")
      raise "Outra instância do WebViewer está fornecendo a integração com IA." unless @file_lock.flock(File::LOCK_EX | File::LOCK_NB)
      descriptor = File.join(@root, "service.json")
      if File.file?(descriptor)
        data = JSON.parse(File.read(descriptor)) rescue {}
        if data["port"].is_a?(Integer)
          begin
            socket = Socket.tcp("127.0.0.1", data["port"], connect_timeout: 1)
            socket.close
            raise "Outra instância do WebViewer está fornecendo a integração com IA."
          rescue SystemCallError, IOError
            nil
          end
        end
      end
      @server = TCPServer.new("127.0.0.1", 0)
      AiBridge.atomic_json(descriptor, version: 1, port: @server.addr[1], instance: @instance)
      @thread = Thread.new do
        loop do
          socket = @server.accept
          accepted = @lock.synchronize do
            if @connections.size < 8
              @connections << socket
              true
            end
          end
          unless accepted
            socket.close
            next
          end
          @threads.reject! { |thread| !thread.alive? }
          @threads << Thread.new { serve(socket) }
        end
      rescue IOError, SystemCallError
        nil
      end
      self
    rescue StandardError
      @server&.close
      @file_lock&.close
      raise
    end

    def enroll(client)
      raise "Aplicativo desconhecido." unless CLIENTS.include?(client)
      path = File.join(@root, "#{client}.json")
      unless File.file?(path)
        AiBridge.atomic_json(path, client: client, token: SecureRandom.hex(32), service: File.join(@root, "service.json"))
      end
      path
    end

    def revoke(client)
      raise "Aplicativo desconhecido." unless CLIENTS.include?(client)
      @lock.synchronize do
        path = File.join(@root, "#{client}.json")
        File.delete(path) if File.file?(path)
        @presence.delete(client)
      end
      # References are shared by the WebViewer and the other AI clients.
      @engine.clear unless client == "openbot"
    end

    def status
      @lock.synchronize do
        { clients: CLIENTS.map { |client| { id: client, configured: File.file?(File.join(@root, "#{client}.json")), connected: @presence.fetch(client, []).any? { |s| !s.closed? } } },
          session: @engine.last_session }
      end
    end

    def stop
      @server&.close
      @lock.synchronize { @connections.each { |socket| socket.close rescue nil } }
      @thread&.join(1)
      @threads.each { |t| t.join(0.2) }
      path = File.join(@root, "service.json")
      File.delete(path) if File.file?(path) && JSON.parse(File.read(path))["instance"] == @instance
    rescue SystemCallError, JSON::ParserError
      nil
    ensure
      @file_lock&.close
    end

    private

    def authorized?(client, token)
      return false unless CLIENTS.include?(client) && token.is_a?(String) && token.size == 64
      data = JSON.parse(File.read(File.join(@root, "#{client}.json")))
      Digest::SHA256.digest(token).bytes.zip(Digest::SHA256.digest(data.fetch("token")).bytes).reduce(0) { |n, (a, b)| n | (a ^ b) }.zero?
    rescue SystemCallError, JSON::ParserError, KeyError
      false
    end

    def serve(socket)
      first = true
      while (line = first ? Timeout.timeout(5) { socket.gets("\n", MAX_MESSAGE + 1) } : socket.gets("\n", MAX_MESSAGE + 1))
        break if line.bytesize > MAX_MESSAGE || !line.end_with?("\n")
        first = false
        request = JSON.parse(line)
        break unless request.is_a?(Hash)
        client = request["client"]
        action = request["action"]
        arguments = request.fetch("arguments", {})
        tool_call = TOOLS.include?(action) && arguments.is_a?(Hash)
        authorized = @lock.synchronize do
          next false unless authorized?(client, request["token"])
          if action == "hello" || tool_call
            sockets = (@presence[client] ||= [])
            sockets << socket unless sockets.include?(socket)
          end
          true
        end
        result = if !authorized
                   { ok: false, session: { state: "unavailable", login_required: false, message: "Conector desativado." },
                     error: { code: "CONNECTOR_DISABLED", message: "Conexão desativada. Conecte novamente nas configurações do WebViewer." } }
                 elsif action == "hello"
                   { ok: true }
                 elsif tool_call
                   @engine.call(action, arguments)
                 else
                   { ok: false, error: { code: "INVALID_REQUEST", message: "Operação inválida." } }
                 end
        socket.write(JSON.generate(result) + "\n")
      end
    rescue JSON::ParserError, IOError, SystemCallError, Timeout::Error
      nil
    ensure
      @lock.synchronize do
        @connections.delete(socket)
        @presence.each_value { |list| list.delete(socket) }
      end
      socket.close rescue nil
    end
  end

  class Client
    def initialize(credential:)
      @credential = credential
    end

    def request(action, arguments = {})
      # Re-read the local capability on every call, so revocation applies immediately.
      credential = JSON.parse(File.read(@credential))
      descriptor = JSON.parse(File.read(credential.fetch("service")))
      port = descriptor["port"]
      raise IOError unless descriptor["version"] == 1 && port.is_a?(Integer) && port.between?(1, 65535)
      if @instance != descriptor["instance"] || !@socket || @socket.closed?
        close
        @socket = Socket.tcp("127.0.0.1", port, connect_timeout: 3)
        @instance = descriptor["instance"]
      end
      Timeout.timeout(180) do
        @socket.write(JSON.generate(client: credential["client"], token: credential["token"], action: action, arguments: arguments) + "\n")
        line = @socket.gets("\n", MAX_MESSAGE + 1)
        raise IOError unless line && line.end_with?("\n") && line.bytesize <= MAX_MESSAGE
        JSON.parse(line)
      end
    rescue SystemCallError, IOError, JSON::ParserError, KeyError, Timeout::Error
      close
      { "ok" => false, "session" => { "state" => "unavailable", "login_required" => false },
        "error" => { "code" => "WEBVIEWER_UNAVAILABLE", "message" => "Abra o WebViewer e confira a conexão em Configurações → Integrações com IA. Não repita automaticamente." } }
    end

    def close
      @socket&.close rescue nil
      @socket = nil
    end
  end
end
