# Ponte local autenticada. Somente cookies do host SoftExpert; nenhum cookie é salvo em arquivo.
require "socket"
require "json"
require "securerandom"
require "digest/sha2"
require "fileutils"
require "tmpdir"
require "timeout"
require_relative "suite_site"

module SessionBridge
  EXTENSION_ID = "gapfabopabcfcmchliddpebbgfopfdoc"
  FIREFOX_ID = "sessao-softexpert@sesuite-webviewer.local"
  EXTENSION_VERSION = "1.6.0"
  NATIVE_NAME = "com.sesuite.webviewer.session"
  MAX_MESSAGE = 512 * 1024

  class Error < StandardError; end

  def self.descriptor_path
    File.join(ENV.fetch("LOCALAPPDATA", Dir.tmpdir), "SESuiteWebViewer", "SessionBridge", "bridge.json")
  end

  def self.key(cookie) = [cookie.fetch("name"), cookie.fetch("domain"), cookie.fetch("path")]

  def self.normalize(cookies)
    raise Error, "Lista de cookies inválida." unless cookies.is_a?(Array) && cookies.size <= 512
    cookies.map do |c|
      raise Error, "Cookie inválido." unless c.is_a?(Hash)
      domain = c["domain"].to_s.downcase
      raise Error, "Domínio fora do SoftExpert." unless SuiteSite.configured? && domain.delete_prefix(".") == SuiteSite.host && !c["partitionKey"]
      raise Error, "Cookie inválido." unless c["name"].is_a?(String) && c["value"].is_a?(String) &&
        c["name"].bytesize <= 4096 && c["value"].bytesize <= 16384 && c["path"].is_a?(String) && c["path"].start_with?("/")
      same_site = c.fetch("sameSite", "unspecified")
      raise Error, "SameSite inválido." unless %w[unspecified no_restriction lax strict].include?(same_site)
      host_only = c.fetch("hostOnly", !domain.start_with?("."))
      domain = host_only ? SuiteSite.host : ".#{SuiteSite.host}"
      result = { "name" => c["name"], "value" => c["value"], "domain" => domain, "path" => c["path"],
                 "secure" => !!c["secure"], "httpOnly" => !!c["httpOnly"], "hostOnly" => !!host_only,
                 "sameSite" => same_site, "session" => c.fetch("session", !c.key?("expirationDate")) }
      unless result["session"]
        expiry = c["expirationDate"]
        raise Error, "Validade inválida." unless expiry.is_a?(Numeric) && expiry.finite?
        result["expirationDate"] = expiry
      end
      result
    end.reject { |c| c["expirationDate"] && c["expirationDate"] <= Time.now.to_f }
      .sort_by { |c| key(c) }.uniq { |c| key(c) }
  end

  def self.index(cookies) = cookies.to_h { |c| [key(c), c] }

  # Aplica apenas mudanças feitas desde a última observação de cada lado.
  def self.merge_changes(state, before, after)
    result, old, current = index(state), index(before), index(after)
    (old.keys | current.keys).each do |key|
      next if old[key] == current[key]
      current.key?(key) ? result[key] = current[key] : result.delete(key)
    end
    result.values
  end

  class CdpStore
    def initialize(logger) = @logger = logger

    def snapshot
      response = @logger.call("Storage.getCookies")
      raise Error, "Aguardando conexão com o app." unless response && !response["error"]
      cookies = response.dig("result", "cookies")
      raise Error, "Não foi possível ler a sessão do app." unless cookies.is_a?(Array)
      SessionBridge.normalize(cookies.filter_map do |c|
        next unless SuiteSite.configured? && c["domain"].to_s.delete_prefix(".").downcase == SuiteSite.host && !c["partitionKey"] && !c["partitionKeyOpaque"]
        { "name" => c["name"], "value" => c["value"], "domain" => c["domain"], "path" => c["path"],
          "secure" => c["secure"], "httpOnly" => c["httpOnly"], "hostOnly" => !c["domain"].start_with?("."),
          "session" => c["session"], "expirationDate" => c["expires"],
          "sameSite" => { "None" => "no_restriction", "Lax" => "lax", "Strict" => "strict" }.fetch(c["sameSite"], "unspecified") }
      end)
    end

    def replace(desired, expected:)
      current = snapshot
      old, present, target = SessionBridge.index(expected), SessionBridge.index(current), SessionBridge.index(desired)
      changes = (present.keys | target.keys).filter_map do |key|
        next if present[key] == target[key] || present[key] != old[key]
        c = target[key] || present[key]
        params = { name: c["name"], value: c["value"], path: c["path"], secure: c["secure"], httpOnly: c["httpOnly"] }
        if c["hostOnly"]
          params[:url] = "#{SuiteSite.origin}#{c['path']}"
        else
          params[:domain] = c["domain"]
        end
        params[:sameSite] = { "no_restriction" => "None", "lax" => "Lax", "strict" => "Strict" }[c["sameSite"]] unless c["sameSite"] == "unspecified"
        params[:expires] = target[key] ? c["expirationDate"] : 1
        params.delete(:expires) if params[:expires].nil?
        params
      end
      unless changes.empty?
        response = @logger.call("Storage.setCookies", { cookies: changes })
        raise Error, "Não foi possível aplicar a sessão no app." unless response && !response["error"]
      end
      snapshot
    end
  end

  class Coordinator
    attr_reader :epoch
    def connected? = !@profiles.empty?

    def initialize(store, on_sync: nil)
      @store, @on_sync = store, on_sync
      @epoch = SecureRandom.hex(16)
      @mutex = Mutex.new
      @profiles = {}
    end

    def exchange(request)
      remote = SessionBridge.normalize(request["cookies"])
      client = request["client"]
      raise Error, "Perfil inválido." unless client.is_a?(String) && client.match?(/\A[a-zA-Z0-9-]{16,80}\z/)
      mode = request["mode"]
      raise Error, "Operação inválida." unless [nil, "edge", "app"].include?(mode)
      @mutex.synchronize do
        raise Error, "Limite de perfis conectados atingido." if !@profiles.key?(client) && @profiles.size >= 32
        profile = @profiles[client] || {}
        local = @store.snapshot
        state = @last_local ? SessionBridge.merge_changes(@state, @last_local, local) : local
        initial = profile[:remote_seen].nil?
        if mode == "app"
          state = local
        elsif mode == "edge" || (initial && @profiles.empty? && !remote.empty?)
          state = remote
        elsif !initial
          confirmed = request["ack"] == profile[:ack]
          base = confirmed ? profile[:last_sent] : profile[:remote_seen]
          if confirmed
            state = SessionBridge.merge_changes(state, base, remote)
          else
            # Resposta perdida/aplicação parcial: não interpreta o eco da nossa
            # última resposta como uma edição nova feita pelo navegador.
            old, current, sent = SessionBridge.index(base), SessionBridge.index(remote), SessionBridge.index(profile[:last_sent])
            changes = SessionBridge.index(state)
            (old.keys | current.keys).each do |key|
              next if old[key] == current[key] || current[key] == sent[key]
              current[key] ? changes[key] = current[key] : changes.delete(key)
            end
            state = changes.values
          end
        end
        actual = @store.replace(state, expected: local)
        @last_local = @state = actual
        profile[:last_sent] = actual
        profile[:remote_seen] = remote
        profile[:ack] = SecureRandom.hex(16)
        @profiles[client] = profile
        @on_sync&.call if initial || mode
        { "ok" => true, "ack" => profile[:ack], "cookies" => actual, "initial" => initial, "count" => actual.size }
      end
    end
  end

  class Server
    def connected? = @coordinator.connected?
    def extension_status
      @presence_lock.synchronize do
        now = @clock.call
        @presence.values.map { |entry| entry.reject { |key, _| key == :clock }.merge(connected: now - entry[:clock] < 20) }
      end
    end

    def touch(request, synced: false)
      client = request["client"].to_s
      raise Error, "Perfil inválido." unless client.match?(/\A[a-zA-Z0-9-]{16,80}\z/)
      browser = request["browser"].is_a?(Hash) ? request["browser"] : { "id" => "edge", "version" => "1.0.0" }
      id = browser["id"].to_s
      raise Error, "Navegador inválido." unless %w[edge chrome brave vivaldi opera chromium firefox].include?(id)
      @presence_lock.synchronize do
        @presence.shift if @presence.size >= 32 && !@presence.key?(client)
        @presence[client] = { browser: id, version: browser["version"].to_s[0, 32], enabled: request["enabled"] != false,
          synced: synced, last_seen: Time.now.to_i, clock: @clock.call }
      end
    end
    def initialize(store:, log:, path: SessionBridge.descriptor_path, on_sync: nil, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @log, @path = log, path
      @coordinator = Coordinator.new(store, on_sync: on_sync)
      @token = SecureRandom.hex(32)
      @clients = []
      @presence = {}
      @presence_lock = Mutex.new
      @clock = clock
    end

    def start
      raise Error, "Configure o endereço do SE Suite antes de sincronizar." unless SuiteSite.configured?
      begin
        current = Client.new(path: @path).request("type" => "status")
        raise Error, "Já existe um app conectado à extensão." if current["ok"]
      rescue SystemCallError, IOError, JSON::ParserError, Timeout::Error
        nil
      end
      @server = TCPServer.new("127.0.0.1", 0)
      FileUtils.mkdir_p(File.dirname(@path))
      temporary = "#{@path}.#{Process.pid}.tmp"
      File.write(temporary, JSON.generate(version: 1, port: @server.addr[1], token: @token), mode: "w", perm: 0o600)
      File.rename(temporary, @path)
      @thread = Thread.new do
        until @stopping
          socket = @server.accept
          @clients.reject! { |t| !t.alive? }
          if @clients.size >= 4
            socket.close
            next
          end
          @clients << Thread.new(socket) { |connection| serve(connection) }
        end
      rescue IOError, SystemCallError
        nil
      end
      @log.line("SESSAO", "--", "integração com navegadores disponível (somente #{SuiteSite.host})")
      self
    rescue StandardError
      @server&.close
      File.delete(temporary) if temporary && File.exist?(temporary)
      raise
    end

    def stop
      @stopping = true
      @server&.close
      @thread&.join(1)
      @clients.each { |thread| thread.join(0.2) }
      File.delete(@path) if File.exist?(@path) && JSON.parse(File.read(@path))["token"] == @token
    rescue SystemCallError, JSON::ParserError
      nil
    end

    def serve(socket)
      request = Timeout.timeout(3) { JSON.parse(socket.gets("\n", MAX_MESSAGE).to_s) }
      token = request["token"].to_s
      # Comparação de comprimento fixo, sem registrar o segredo ou os cookies.
      valid = Digest::SHA256.digest(token).bytes.zip(Digest::SHA256.digest(@token).bytes).reduce(0) { |n, (a, b)| n | (a ^ b) }.zero?
      response = if !valid
                   { "ok" => false, "error" => "Conexão não autorizada." }
                 elsif request["type"] == "status"
                   { "ok" => true, "version" => 2 }
                 elsif request["type"] == "hello"
                   touch(request)
                   { "ok" => true, "site" => SuiteSite.info }
                 elsif request["type"] == "exchange"
                   raise Error, "Servidor alterado. Atualize a configuração da extensão." unless request["origin"] == SuiteSite.origin
                   touch(request)
                   response = @coordinator.exchange(request)
                   touch(request, synced: true)
                   response
                 else
                   { "ok" => false, "error" => "Operação inválida." }
                 end
      socket.write(JSON.generate(response) + "\n")
    rescue Error => e
      socket.write(JSON.generate(ok: false, error: e.message) + "\n") rescue nil
    rescue StandardError
      socket.write(JSON.generate(ok: false, error: "Não foi possível sincronizar a sessão.") + "\n") rescue nil
    ensure
      socket.close rescue nil
    end
  end

  class Client
    def initialize(path: SessionBridge.descriptor_path) = @path = path

    def request(payload)
      descriptor = JSON.parse(File.read(@path))
      port = descriptor["port"]
      raise Error, "Conexão local inválida." unless descriptor["version"] == 1 && port.is_a?(Integer) && port.between?(1, 65535)
      Timeout.timeout(10) do
        socket = TCPSocket.new("127.0.0.1", port)
        socket.write(JSON.generate(payload.merge("token" => descriptor.fetch("token"))) + "\n")
        JSON.parse(socket.gets("\n", MAX_MESSAGE).to_s)
      ensure
        socket&.close
      end
    end
  end

  module NativeProtocol
    def self.allowed_caller?(origin, firefox_id)
      return true if origin == "chrome-extension://#{EXTENSION_ID}/"
      return false unless firefox_id == FIREFOX_ID && origin.is_a?(String) && File.file?(origin)
      manifest = JSON.parse(File.read(origin))
      return false unless manifest.is_a?(Hash)
      expected_exe = ENV["OCRAN_EXECUTABLE"] || $PROGRAM_NAME
      manifest["name"] == NATIVE_NAME && manifest["type"] == "stdio" && manifest["allowed_extensions"] == [FIREFOX_ID] &&
        File.expand_path(manifest["path"].to_s).downcase == File.expand_path(expected_exe).downcase
    rescue SystemCallError, JSON::ParserError
      false
    end
    def self.read_exact(input, length)
      buffer = +"".b
      while buffer.bytesize < length
        chunk = input.read(length - buffer.bytesize)
        return nil if chunk.nil? && buffer.empty?
        raise Error, "Mensagem incompleta." unless chunk && !chunk.empty?
        buffer << chunk
      end
      buffer
    end

    def self.run(input, output, origin:, firefox_id: nil, client: Client.new)
      return unless allowed_caller?(origin, firefox_id)
      input.binmode
      output.binmode
      while (header = read_exact(input, 4))
        length = header.unpack1("L<")
        break unless length.between?(1, MAX_MESSAGE)
        payload = JSON.parse(read_exact(input, length))
        begin
          raise Error, "Operação inválida." unless payload.is_a?(Hash) && %w[exchange status hello].include?(payload["type"])
          response = client.request(payload.slice("type", "cookies", "client", "mode", "ack", "browser", "enabled", "origin"))
        rescue SystemCallError, IOError, JSON::ParserError, Timeout::Error
          response = { "ok" => false, "offline" => true, "error" => "Abra a versão do app com integração de navegadores." }
        rescue Error => e
          response = { "ok" => false, "error" => e.message }
        end
        encoded = JSON.generate(response)
        break if encoded.bytesize > MAX_MESSAGE
        output.write([encoded.bytesize].pack("L<") + encoded)
        output.flush
      end
    rescue Error, JSON::ParserError, IOError
      nil
    end
  end
end
