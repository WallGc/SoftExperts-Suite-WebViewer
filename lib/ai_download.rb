require "fileutils"
require_relative "office_convert"
begin
  require "win32/registry" # carregado ao iniciar para o OCRAN empacotar
rescue LoadError
  nil
end

# Destino dos arquivos que a IA baixa a pedido do usuário: sempre a subpasta "SE Suite" da pasta
# Downloads do Windows. O cliente de IA não escolhe o caminho e nada existente é sobrescrito.
module AiDownload
  FOLDER = "{374DE290-123F-4565-9164-39C4925E467B}"
  # Formatos que o Windows executa ao abrir: o arquivo vem de anexo, então não é gravado.
  BLOCKED = %w[.exe .com .scr .pif .msi .msp .msix .appx .bat .cmd .ps1 .psm1 .vbs .vbe .js .jse .wsf .wsh .hta .lnk .url .reg .cpl .jar .chm .iso .img .vhd .vhdx .scf .inf .application .jnlp].freeze
  RESERVED = /\A(?:con|prn|aux|nul|com\d|lpt\d)(?:\.|\z)/i
  module_function

  def root
    base = begin
      Win32::Registry::HKEY_CURRENT_USER.open("Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\User Shell Folders") { |key| key[FOLDER] }
        .to_s.gsub(/%([^%]+)%/) { ENV[$1].to_s }.tr("\\", "/")
    rescue StandardError, LoadError
      ""
    end
    base = File.join(Dir.home, "Downloads") unless File.directory?(base)
    File.join(base, "SE Suite")
  end

  def blocked?(name) = BLOCKED.include?(File.extname(file_name(name)).downcase)

  def file_name(name)
    clean = name.to_s.scrub("_").tr("\\", "/").split("/").last.to_s.gsub(/[<>:"|?*\x00-\x1f\u202a-\u202e\u2066-\u2069]/, "_").sub(/[. ]+\z/, "").strip
    clean = "_#{clean}" if clean.match?(RESERVED)
    extension = File.extname(clean)[0, 12].to_s
    stem = File.basename(clean, ".*")[0, 120].to_s.strip
    stem = "arquivo" if stem.empty?
    stem + extension
  end

  # Grava sem sobrescrever: "nome (2).pdf" quando já existe.
  def save(bytes, name, folder: root)
    FileUtils.mkdir_p(folder)
    name = file_name(name)
    extension = File.extname(name)
    (1..500).each do |number|
      path = File.join(folder, number == 1 ? name : "#{File.basename(name, extension)} (#{number})#{extension}")
      begin
        File.open(path, File::WRONLY | File::CREAT | File::EXCL | File::BINARY) { |file| file.write(bytes) }
        return path
      rescue Errno::EEXIST
        next
      rescue StandardError
        File.delete(path) if File.file?(path) && File.size(path) < bytes.bytesize
        raise
      end
    end
    raise "Há arquivos demais com esse nome na pasta de destino."
  end
end
