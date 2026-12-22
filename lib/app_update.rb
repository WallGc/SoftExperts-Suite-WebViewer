require "json"
require "net/http"
require "uri"
require "digest"
require "fileutils"
require_relative "app_paths"
require_relative "hidden_process"

module AppUpdate
  SCRIPT = File.expand_path("../packaging/Update.ps1", __dir__)
  @guard = Mutex.new
  @progress_callback = nil

  def self.running_version
    JSON.parse(File.read(File.expand_path("../release.json", __dir__)), encoding: "UTF-8")["version"]
  rescue StandardError
    nil
  end

  def self.version_parts(version)
    version.to_s.match?(/\A\d+\.\d+\.\d+\z/) ? version.split(".").map(&:to_i) : nil
  end

  def self.on_progress(&block)
    @progress_callback = block
  end

  def self.report_progress(percent, status, message, version: nil, done: false)
    @progress_callback&.call({ percent: percent, status: status, message: message, version: version, done: done })
  end

  # O status também é observado quando a atualização parte do atalho do Windows.
  def self.state
    root = AppPaths.install_root
    return { status: "unavailable", busy: false } unless root
    path = File.join(root, "update-status.json")
    data = File.file?(path) ? JSON.parse(File.read(path, encoding: "bom|utf-8"), symbolize_names: true) : {}
    data = {} unless data.is_a?(Hash)
    installed = File.read(File.join(root, "current.txt")).strip
    current = version_parts(running_version) || version_parts(installed)
    if current && (selected = version_parts(installed)) && (selected <=> current) == 1
      return { status: "ready", version: installed, busy: false }
    end
    version = version_parts(data[:version])
    status = data[:status].to_s
    status = "current" if version && current && (version <=> current) <= 0
    status = "error" if @error
    { status: @operation || status, version: version ? data[:version] : nil,
      error: @error || data[:error], busy: !!@operation || status == "downloading" }
  rescue StandardError
    { status: @operation || "idle", busy: !!@operation }
  end

  def self.changed = @on_change&.call

  def self.monitor(interval: 2, &on_change)
    return unless AppPaths.install_root
    @on_change = on_change
    Thread.new do
      previous = nil
      loop do
        current = state
        if current != previous
          previous = current
          changed
        end
        sleep interval
      end
    end
  end

  # Native Ruby update check - returns release info without installing
  def self.check_for_updates
    root = AppPaths.install_root
    return { status: "unavailable", error: "Não instalado" } unless root

    metadata_path = File.join(root, "versions", File.read(File.join(root, "current.txt")).strip, "release.json")
    return { status: "error", error: "Metadados da versão não encontrados" } unless File.file?(metadata_path)

    metadata = JSON.parse(File.read(metadata_path), encoding: "UTF-8")
    repo = metadata["repository"]
    return { status: "error", error: "Repositório não configurado" } unless repo

    uri = URI("https://api.github.com/repos/#{repo}/releases/latest")
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = true
    http.read_timeout = 30
    req = Net::HTTP::Get.new(uri)
    req["Accept"] = "application/vnd.github+json"
    req["User-Agent"] = "SESuiteWebViewer-Updater"
    req["X-GitHub-Api-Version"] = "2022-11-28"

    response = http.request(req)
    return { status: "error", error: "Falha na requisição: #{response.code}" } unless response.code == "200"

    release = JSON.parse(response.body)
    return { status: "error", error: "Release instável (draft/prerelease)" } if release["draft"] || release["prerelease"]

    version = release["tag_name"].sub(/^v/, "")
    return { status: "error", error: "Versão inválida" } unless version.match?(/\A\d+\.\d+\.\d+\z/)

    current_version = running_version
    if version_parts(version) <= version_parts(current_version)
      write_status("current", current_version)
      return { status: "current", version: current_version }
    end

    asset_name = metadata["asset"]
    asset = release["assets"].find { |a| a["name"] == asset_name }
    checksum_asset = release["assets"].find { |a| a["name"] == "#{asset_name}.sha256" }
    return { status: "error", error: "Pacote ou checksum não encontrado na release" } unless asset && checksum_asset

    write_status("available", version)
    { status: "available", version: version, asset_url: asset["browser_download_url"], checksum_url: checksum_asset["browser_download_url"], asset_name: asset_name }
  rescue StandardError => e
    { status: "error", error: e.message }
  end

  # Native Ruby download with progress
  def self.download_update(asset_url, checksum_url, asset_name, install_root)
    report_progress(0, "downloading", "Conectando ao servidor…")
    
    # Download checksum first
    checksum_uri = URI(checksum_url)
    http = Net::HTTP.new(checksum_uri.host, checksum_uri.port)
    http.use_ssl = true
    req = Net::HTTP::Get.new(checksum_uri)
    req["User-Agent"] = "SESuiteWebViewer-Updater"
    response = http.request(req)
    return { error: "Falha ao baixar checksum" } unless response.code == "200"
    expected_sha256 = response.body.strip
    return { error: "Checksum SHA-256 inválido" } unless expected_sha256.match?(/\A[a-fA-F0-9]{64}\z/)

    report_progress(5, "downloading", "Baixando pacote de atualização…")

    # Download package with progress
    package_uri = URI(asset_url)
    download_dir = File.join(install_root, "download-#{SecureRandom.hex(8)}")
    FileUtils.mkdir_p(download_dir)
    package_path = File.join(download_dir, asset_name)

    http = Net::HTTP.new(package_uri.host, package_uri.port)
    http.use_ssl = true
    req = Net::HTTP::Get.new(package_uri)
    req["User-Agent"] = "SESuiteWebViewer-Updater"

    total_size = nil
    downloaded = 0

    http.request(req) do |response|
      return { error: "Falha no download: #{response.code}" } unless response.code == "200"
      total_size = response["Content-Length"]&.to_i
      
      File.open(package_path, "wb") do |file|
        response.read_body do |chunk|
          file.write(chunk)
          downloaded += chunk.bytesize
          if total_size && total_size > 0
            percent = 5 + ((downloaded.to_f / total_size) * 80).round
            report_progress(percent, "downloading", "Baixando… #{format_bytes(downloaded)} / #{format_bytes(total_size)}")
          end
        end
      end
    end

    report_progress(85, "downloading", "Verificando integridade…")
    
    # Verify SHA256
    actual_sha256 = Digest::SHA256.file(package_path).hexdigest
    return { error: "Falha na verificação SHA-256" } unless actual_sha256.casecmp?(expected_sha256)

    report_progress(90, "downloading", "Download verificado com sucesso")
    { package_path: package_path, download_dir: download_dir }
  rescue StandardError => e
    { error: e.message }
  ensure
    # Don't clean up here - let the install step handle it
  end

  def self.format_bytes(bytes)
    units = %w[B KB MB GB]
    i = 0
    while bytes >= 1024 && i < units.size - 1
      bytes /= 1024.0
      i += 1
    end
    "#{bytes.round(1)} #{units[i]}"
  end

  # Write status to update-status.json
  def self.write_status(status, version = nil, error: nil)
    root = AppPaths.install_root
    return unless root
    data = { status: status, checked_at: Time.now.utc.iso8601 }
    data[:version] = version if version
    data[:error] = error if error
    path = File.join(root, "update-status.json")
    File.write(path, JSON.pretty_generate(data), encoding: "UTF-8")
  end

  # Main update flow: check -> download -> install (via PowerShell for package extraction)
  def self.start(interactive: false, install: false, &progress_block)
    root = AppPaths.install_root
    return false unless root
    
    if progress_block
      on_progress(&progress_block)
    elsif block_given?
      on_progress { |p| yield(p) }
    end

    @guard.synchronize do
      return false if @operation
      @operation = install ? "installing" : "checking"
      @error = nil
    end
    changed
    report_progress(0, @operation, install ? "Preparando instalação…" : "Verificando atualizações…")

    Thread.new do
      begin
        # Step 1: Check for updates
        check_result = check_for_updates
        
        if check_result[:status] == "current"
          report_progress(100, "success", "Você já está na versão mais recente (#{check_result[:version]}).", version: check_result[:version], done: true)
        elsif check_result[:status] == "available"
          if install || interactive
            # Step 2: Download
            report_progress(0, "downloading", "Iniciando download da versão #{check_result[:version]}…")
            download_result = download_update(check_result[:asset_url], check_result[:checksum_url], check_result[:asset_name], root)
            
            if download_result[:error]
              @error = download_result[:error]
              write_status("error", check_result[:version], error: @error)
              report_progress(100, "error", "Falha no download: #{@error}", version: check_result[:version], done: true)
            else
              # Step 3: Install (delegate to PowerShell for package extraction)
              report_progress(95, "installing", "Instalando atualização…")
              
              # Use PowerShell for the actual installation (handles package extraction, version switching)
              args = [
                File.join(ENV.fetch("WINDIR"), "System32", "WindowsPowerShell", "v1.0", "powershell.exe"),
                "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                "-File", SCRIPT, "-InstallRoot", root, "-Install"
              ]
              
              HiddenProcess.start(*args, wait: true)
              
              # Verify installation
              new_installed = File.read(File.join(root, "current.txt")).strip rescue nil
              if new_installed == check_result[:version]
                write_status("ready", check_result[:version])
                report_progress(100, "success", "Versão #{check_result[:version]} instalada com sucesso. Reinicie o aplicativo.", version: check_result[:version], done: true)
              else
                @error = "Instalação não confirmada"
                write_status("error", check_result[:version], error: @error)
                report_progress(100, "error", "Falha na instalação: #{@error}", version: check_result[:version], done: true)
              end
              
              # Cleanup download directory
              FileUtils.rm_rf(download_result[:download_dir]) if download_result[:download_dir]
            end
          else
            # Just notify that update is available
            report_progress(100, "available", "Versão #{check_result[:version]} disponível. Clique em Atualizar para instalar.", version: check_result[:version], done: true)
          end
        else
          @error = check_result[:error] || "Erro desconhecido"
          write_status("error", nil, error: @error)
          report_progress(100, "error", "Erro: #{@error}", done: true)
        end
      rescue StandardError => e
        @error = e.message
        write_status("error", nil, error: @error)
        report_progress(100, "error", "Falha: #{@error}", done: true)
      ensure
        @guard.synchronize { @operation = nil }
        @progress_callback = nil
        changed
      end
    end
    true
  end

  def self.cancel
    @guard.synchronize do
      @operation = nil
    end
    changed
  end
end