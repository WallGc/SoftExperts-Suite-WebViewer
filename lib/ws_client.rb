# Cliente WebSocket mínimo (RFC 6455) usando apenas a stdlib.
# Suficiente para falar com o endpoint DevTools (CDP) do WebView2 em 127.0.0.1.

require "socket"
require "securerandom"

class WsClient
  class Closed < StandardError; end

  MAX_FRAME = 512 * 1024 * 1024

  def initialize(host, port, path)
    @sock = TCPSocket.new(host, port)
    @sock.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
    @write_lock = Mutex.new
    handshake(host, port, path)
  end

  def send_text(str)
    payload = str.b
    header = [0x81].pack("C") # FIN + opcode texto
    len = payload.bytesize
    header << if len < 126
                [0x80 | len].pack("C")
              elsif len < 65_536
                [0x80 | 126, len].pack("Cn")
              else
                [0x80 | 127, len].pack("CQ>")
              end
    mask = SecureRandom.random_bytes(4)
    header << mask
    mask_bytes = mask.bytes
    masked = payload.bytes.each_with_index.map { |b, i| b ^ mask_bytes[i & 3] }.pack("C*")
    @write_lock.synchronize { @sock.write(header, masked) }
  end

  # Retorna a próxima mensagem de texto completa (String UTF-8). Lança Closed ao fechar.
  def read_message
    buffer = +""
    loop do
      b1, b2 = read_exact(2).unpack("CC")
      fin = b1 & 0x80 != 0
      opcode = b1 & 0x0f
      len = b2 & 0x7f
      len = read_exact(2).unpack1("n") if len == 126
      len = read_exact(8).unpack1("Q>") if len == 127
      # tamanho absurdo = fluxo fora de sincronia: encerra (o logger reconecta) em vez de travar/estourar
      raise Closed, "quadro WebSocket inválido (#{len} bytes)" if len > MAX_FRAME
      mask = (b2 & 0x80 != 0) ? read_exact(4).bytes : nil
      data = len.zero? ? +"" : read_exact(len)
      data = data.bytes.each_with_index.map { |b, i| b ^ mask[i & 3] }.pack("C*") if mask

      case opcode
      when 0x8 then raise Closed, "conexão fechada pelo servidor"
      when 0x9 then send_control(0xA, data) # ping -> pong
      when 0xA then next
      when 0x0, 0x1, 0x2
        buffer << data
        return buffer.force_encoding(Encoding::UTF_8) if fin
      end
    end
  end

  def close
    send_control(0x8, "") rescue nil
    @sock.close rescue nil
  end

  private

  def handshake(host, port, path)
    key = [SecureRandom.random_bytes(16)].pack("m0")
    @sock.write("GET #{path} HTTP/1.1\r\n" \
                "Host: #{host}:#{port}\r\n" \
                "Upgrade: websocket\r\n" \
                "Connection: Upgrade\r\n" \
                "Sec-WebSocket-Key: #{key}\r\n" \
                "Sec-WebSocket-Version: 13\r\n\r\n")
    status = @sock.gets
    raise "handshake WebSocket falhou: #{status.inspect}" unless status&.include?(" 101 ")
    while (line = @sock.gets) && line != "\r\n"; end
  end

  def send_control(opcode, data)
    data = data.b
    mask = SecureRandom.random_bytes(4)
    masked = data.bytes.each_with_index.map { |b, i| b ^ mask.bytes[i & 3] }.pack("C*")
    @write_lock.synchronize { @sock.write([0x80 | opcode, 0x80 | data.bytesize].pack("CC"), mask, masked) }
  end

  def read_exact(n)
    out = +"".b
    while out.bytesize < n
      begin
        chunk = @sock.readpartial([n - out.bytesize, 1 << 20].min)
      rescue EOFError
        chunk = nil
      end
      raise Closed, "socket encerrado" if chunk.nil? || chunk.empty?
      out << chunk
    end
    out
  end
end
