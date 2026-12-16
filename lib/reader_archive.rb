# Lê ZIPs recebidos do Suite sem executar arquivos nem usar nomes do pacote como caminhos locais.
require "zlib"

module ReaderArchive
  LIMIT = 512 * 1024 * 1024
  module_function

  def entries(bytes)
    tail = bytes.rindex("PK\x05\x06".b) or raise "ZIP inválido: diretório não encontrado"
    raise "ZIP incompleto" if tail + 22 > bytes.bytesize
    disk, central_disk, disk_count, count, size, offset, comment = bytes.byteslice(tail + 4, 18).unpack("vvvvVVv")
    raise "ZIP multipartes ou ZIP64 não suportado" unless disk.zero? && central_disk.zero? && disk_count == count && count < 65535
    raise "ZIP inválido" if offset + size > tail || tail + 22 + comment > bytes.bytesize
    result = []
    total = 0
    count.times do
      raise "Diretório ZIP inválido" unless bytes.byteslice(offset, 4) == "PK\x01\x02".b
      _, _, flags, method, _, _, crc, packed, expanded, name_size, extra_size, comment_size, _, _, _, local =
        bytes.byteslice(offset + 4, 42).unpack("vvvvvvVVVvvvvvVV")
      raw_name = bytes.byteslice(offset + 46, name_size)
      name = raw_name.dup.force_encoding(flags & 0x800 == 0 ? "IBM437" : "UTF-8").encode("UTF-8", invalid: :replace, undef: :replace)
      offset += 46 + name_size + extra_size + comment_size
      next if name.end_with?("/", "\\") || name.start_with?("__MACOSX/")
      raise "Arquivo ZIP protegido por senha" unless flags & 1 == 0
      total += expanded
      raise "Pacote excede o limite de leitura" if total > LIMIT
      raise "Entrada ZIP inválida" unless bytes.byteslice(local, 4) == "PK\x03\x04".b
      nl, el = bytes.byteslice(local + 26, 4).unpack("vv")
      compressed = bytes.byteslice(local + 30 + nl + el, packed)
      raise "Arquivo ZIP incompleto" unless compressed && compressed.bytesize == packed
      data = case method
             when 0 then compressed
             when 8
               inflater = Zlib::Inflate.new(-Zlib::MAX_WBITS)
               begin
                 output = "".b
                 # Valida o tamanho durante a expansão, inclusive para cabeçalhos adulterados.
                 (0...compressed.bytesize).step(1024) do |pos|
                   inflater.inflate(compressed.byteslice(pos, 1024)) do |chunk|
                     output << chunk
                     raise "Entrada ZIP excede o tamanho declarado" if output.bytesize > expanded || output.bytesize > LIMIT
                   end
                 end
                 output
               ensure
                 inflater.close
               end
             else raise "Compressão ZIP não suportada (#{method})"
             end
      raise "Integridade do ZIP inválida" unless data.bytesize == expanded && Zlib.crc32(data) == crc
      result << { name: name, body: data }
    end
    result
  end
end
