# Prepara documentos do Office usando o Word/Excel instalados na máquina (automação COM,
# sem janela), para o leitor do app conseguir exibir:
#   Word -> .pdf (preserva paginação e margens; campos DOCVARIABLE preenchidos com o .exp)
#   .xls/.xlt      -> .xlsx (Excel; exibido pelo leitor de planilhas do app)
# Roda via PowerShell (sem gems). Usa instâncias próprias do Word/Excel, mantidas ligadas entre documentos.

require "json"
require "digest/sha2"
require "fileutils"
require "openssl"
require_relative "hidden_process"
require "tmpdir"
begin
  require "win32/registry" # carregado ao iniciar para o OCRAN empacotar
rescue LoadError
  nil
end

module OfficeConvert
  WORD_EXTS = %w[.doc .dot .rtf .wpd .docx .docm .dotx .dotm].freeze
  EXCEL_EXTS = %w[.xls .xlt].freeze
  TIMEOUT = 90
  CACHE_LIMIT = 256 * 1024 * 1024
  @cache_guard = Mutex.new
  @cache_locks = {}

  module_function

  def target_ext(ext)
    return ".pdf" if WORD_EXTS.include?(ext)
    return ".xlsx" if EXCEL_EXTS.include?(ext)
    nil
  end

  def available?(app) # "Word" / "Excel"
    @available ||= {}
    return @available[app] if @available.key?(app)
    @available[app] = begin
      require "win32/registry"
      Win32::Registry::HKEY_CLASSES_ROOT.open("#{app}.Application\\CLSID") { true }
    rescue StandardError, LoadError
      false
    end
  end

  # Converte `src` e devolve o caminho do arquivo novo (ou lança RuntimeError com o motivo).
  # vars: variáveis do documento (.exp) aplicadas antes de atualizar os campos (Word).
  def convert(src, vars: {}, password: nil)
    ext = File.extname(src).downcase
    out_ext = target_ext(ext) or raise "formato #{ext} não é convertido"
    app = WORD_EXTS.include?(ext) ? "Word" : "Excel"
    raise "#{app} não está instalado nesta máquina" unless available?(app)
    dst = src.sub(/\.\w+\z/, "") + "-convertido#{out_ext}"
    convert_cached(src, dst, vars, password, app, out_ext)
  end

  def convert_cached(src, dst, vars, password, app, out_ext)
    key = Digest::SHA256.hexdigest(Digest::SHA256.file(src).hexdigest + JSON.generate(vars.sort.to_h) + password.to_s)
    lock = @cache_guard.synchronize { @cache_locks[key] ||= Mutex.new }
    lock.synchronize do
      hit = @cache_guard.synchronize do
        cached = @cache_root && File.join(@cache_root, "#{key}#{out_ext}")
        if cached && File.file?(cached)
          FileUtils.cp(cached, dst)
          true
        end
      end
      return dst if hit
      convert_file(src, dst, vars, password, app)
      begin
        @cache_guard.synchronize do
          size = File.size(dst)
          if size <= CACHE_LIMIT
            @cache_root ||= Dir.mktmpdir("sesuite-office-cache-")
            # Cache privado deste processo, com descarte das prévias mais antigas.
            files = Dir[File.join(@cache_root, "*.*")].select { |file| File.file?(file) }
            total = files.sum { |file| File.size(file) }
            files.sort_by { |file| File.mtime(file) }.each do |file|
              break if total + size <= CACHE_LIMIT
              total -= File.size(file)
              File.delete(file)
            end
            FileUtils.cp(dst, File.join(@cache_root, "#{key}#{out_ext}"))
          end
        end
      rescue SystemCallError, IOError
        # Falha no cache não impede usar a prévia que já foi convertida.
      end
      dst
    end
  end

  def cleanup_cache
    root = @cache_guard.synchronize do
      value = @cache_root
      @cache_root = nil
      value
    end
    return unless root && File.directory?(root)
    path = File.expand_path(root)
    prefix = File.expand_path(Dir.tmpdir).tr("\\", "/").downcase + "/"
    if path.tr("\\", "/").downcase.start_with?(prefix) && File.basename(path).start_with?("sesuite-office-cache-")
      FileUtils.remove_entry_secure(path)
    end
  rescue SystemCallError
    nil
  end

  def convert_file(src, dst, vars, password, app)
    values = vars.reject { |k, _| k != k.upcase }
    attempts = 0
    begin
      attempts += 1
      error = worker(app).convert(win(src), win(dst), values, password.to_s)
    rescue WorkerGone
      retry if attempts < 2
      raise "#{app} não converteu: o #{app} foi encerrado durante a conversão"
    end
    raise "#{app} não converteu: #{error.strip.lines.first(3).join(' ').strip[0, 300]}" if error
    raise "#{app} não converteu: arquivo vazio" unless File.file?(dst) && File.size(dst).positive?
    dst
  end

  def win(path) = path.tr("/", "\\")

  # ------------------------------------------------------------------ Word/Excel mantidos ligados
  # Ligar o PowerShell e o Office leva segundos; converter com eles prontos, décimos. Cada
  # aplicativo tem um processo oculto próprio, que atende um arquivo por vez e se encerra
  # sozinho depois de IDLE segundos parado ou se o WebViewer terminar.
  IDLE = 300
  WorkerGone = Class.new(StandardError)
  @workers = {}
  @workers_guard = Mutex.new

  def worker(app)
    @workers_guard.synchronize do
      current = @workers[app]
      current&.usable? ? current : (@workers[app] = Worker.new(app))
    end
  end

  # Pede para os processos terminarem (a conversão em andamento é concluída antes).
  def stop_workers
    @workers_guard.synchronize do
      @workers.each_value(&:stop)
      @workers.clear
    end
  end

  class Worker
    attr_reader :pid

    def initialize(app)
      @lock = Mutex.new
      @sequence = 0
      @key = OpenSSL::Random.random_bytes(32)
      @dir = Dir.mktmpdir("sesuite-office-")
      script = LOOP_PS.sub("#APP#") { app == "Word" ? WORD_PS : EXCEL_PS }
      @pid = HiddenProcess.start("powershell.exe", "-NoProfile", "-NonInteractive", "-STA", "-ExecutionPolicy", "Bypass",
        "-EncodedCommand", [script.encode("UTF-16LE")].pack("m0"),
        env: { "HC_DIR" => OfficeConvert.win(@dir), "HC_KEY" => [@key].pack("m0"), "HC_PARENT" => Process.pid.to_s, "HC_IDLE" => IDLE.to_s })
    end

    def usable? = !@stopped && alive?

    def stop
      @stopped = true
      File.write(File.join(@dir, "stop"), "")
    rescue SystemCallError
      nil # já terminou e removeu a pasta
    end

    # nil = convertido; String = motivo da falha. WorkerGone = processo terminou sem responder.
    def convert(src, dst, vars, password)
      @lock.synchronize do
        base = File.join(@dir, (@sequence += 1).to_s)
        job = { src: src, dst: dst, vars: vars, pwd: encrypt(password) }
        File.write("#{base}.tmp", JSON.generate(job), encoding: "UTF-8")
        File.rename("#{base}.tmp", "#{base}.job")
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT
        until File.file?("#{base}.out")
          raise WorkerGone unless alive?
          if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            @stopped = true
            Process.kill(:KILL, @pid) rescue nil
            FileUtils.rm_rf(@dir)
            return "tempo esgotado (#{TIMEOUT}s)"
          end
          sleep 0.03
        end
        error = File.read("#{base}.out", encoding: "bom|utf-8")
        File.delete("#{base}.out")
        error.empty? ? nil : error
      end
    rescue SystemCallError
      raise WorkerGone # a pasta some quando o processo termina
    end

    private

    def alive?
      Process.kill(0, @pid)
      true
    rescue SystemCallError
      false
    end

    # A senha do documento não fica legível em disco: a chave só existe nos dois processos.
    def encrypt(password)
      return "" if password.empty?
      cipher = OpenSSL::Cipher.new("aes-256-cbc").encrypt
      cipher.key = @key
      iv = cipher.random_iv
      [iv + cipher.update(password.b) + cipher.final].pack("m0")
    end
  end

  # Define Start-App, Convert-File e Test-Foreign (arquivo do usuário aberto nesta instância).
  LOOP_PS = <<~'PS'
    $ErrorActionPreference = 'Stop'
    $dir = $env:HC_DIR; $app = $null
    $utf8 = New-Object Text.UTF8Encoding $false
    $aes = [Security.Cryptography.Aes]::Create(); $aes.Key = [Convert]::FromBase64String($env:HC_KEY)
    function Unprotect-Text($text) {
      if (-not $text) { return '' }
      $raw = [Convert]::FromBase64String($text)
      $plain = $aes.CreateDecryptor($aes.Key, [byte[]]$raw[0..15]).TransformFinalBlock($raw, 16, $raw.Length - 16)
      [Text.Encoding]::UTF8.GetString($plain)
    }
    #APP#
    try {
      $parent = Get-Process -Id ([int]$env:HC_PARENT)
      $idle = [Diagnostics.Stopwatch]::StartNew(); $tick = [Diagnostics.Stopwatch]::StartNew()
      while ($true) {
        $next = [IO.Directory]::GetFiles($dir, '*.job')
        if ($next.Length -eq 0) {
          if ([IO.File]::Exists("$dir\stop") -or $idle.Elapsed.TotalSeconds -gt [int]$env:HC_IDLE) { break }
          if ($tick.ElapsedMilliseconds -gt 1000) {
            if ($parent.HasExited -or ($app -and (Test-Foreign))) { break }
            $tick.Restart()
          }
          Start-Sleep -Milliseconds 30
          continue
        }
        $base = $next[0].Substring(0, $next[0].Length - 4)
        $message = ''
        try {
          $job = [IO.File]::ReadAllText("$base.job", $utf8) | ConvertFrom-Json
          if (-not $app) { $app = Start-App }
          Convert-File $job.src $job.dst $job.vars (Unprotect-Text $job.pwd)
        } catch {
          $message = $_.Exception.ToString()
          # aplicativo caiu: termina sem responder e o WebViewer tenta de novo com outro
          if ($app) { try { [void]$app.Version } catch { break } }
        }
        [IO.File]::Delete("$base.job")
        [IO.File]::WriteAllText("$base.res", $message, $utf8)
        [IO.File]::Move("$base.res", "$base.out")
        $idle.Restart()
      }
    } finally {
      if ($app) {
        # nunca fecha arquivo do usuário: se algum foi aberto aqui, só entrega a janela a ele
        try { if (Test-Foreign) { $app.Visible = $true } else { Stop-App } } catch {}
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($app)
      }
      Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
  PS

  WORD_PS = <<~'PS'
    function Start-App { $w = New-Object -ComObject Word.Application; $w.Visible = $false; $w }
    function Stop-App { $app.Quit() }
    function Test-Foreign { $app.Documents.Count -gt 0 }
    function Convert-File($src, $dst, $vars, $secret) {
      $doc = $null
      $app.ScreenUpdating = $false
      $app.DisplayAlerts = 0
      $app.AutomationSecurity = 3   # macros desligadas
      try {
        $missing = [Type]::Missing
        # Open(FileName, ConfirmConversions, ReadOnly, AddToRecentFiles, PasswordDocument, PasswordTemplate,
        #      Revert, WritePasswordDocument, WritePasswordTemplate, Format, Encoding, Visible)
        # Senha vazia explícita evita um diálogo invisível em documentos protegidos.
        $doc = $app.Documents.Open($src, $false, $true, $false, $secret, $secret, $false, $secret, $secret, $missing, $missing, $false)
        foreach ($p in $vars.PSObject.Properties) {
          try { $doc.Variables.Item($p.Name).Value = [string]$p.Value } catch { try { [void]$doc.Variables.Add($p.Name, [string]$p.Value) } catch {} }
        }
        # Atualiza apenas DOCVARIABLE quando há valores do Suite. Atualizar todos os campos
        # também refazia sumários e conexões externas, podendo prender a conversão por minutos.
        if (@($vars.PSObject.Properties).Count -gt 0) {
          foreach ($story in $doc.StoryRanges) {
            $r = $story
            while ($r -ne $null) {
              foreach ($field in $r.Fields) {
                if ($field.Code.Text -match '^\s*DOCVARIABLE\s+(?:"([^"]+)"|([^\s\\]+))') {
                  $variableName = if ($Matches[1]) { $Matches[1] } else { $Matches[2] }
                  if ($null -ne $vars.PSObject.Properties[$variableName]) { try { [void]$field.Update() } catch {} }
                }
              }
              $r = $r.NextStoryRange
            }
          }
        }
        # ExportAsFixedFormat faz a paginação; não a executa uma segunda vez antes de exportar.
        $doc.ExportAsFixedFormat($dst, 17)   # wdExportFormatPDF
      } finally {
        # sem argumentos: no PowerShell, Close(0) do Word exige [ref] e falha
        if ($doc) { try { $doc.Saved = $true; $doc.Close() } catch {} }
        # parado, volta ao normal: o Windows pode abrir nele um arquivo do usuário
        try { $app.AutomationSecurity = 2; $app.DisplayAlerts = -1; $app.ScreenUpdating = $true } catch {}
      }
    }
  PS

  EXCEL_PS = <<~'PS'
    function Start-App {
      $x = New-Object -ComObject Excel.Application
      $x.Visible = $false
      $x.AskToUpdateLinks = $false
      $x.IgnoreRemoteRequests = $true # planilhas que o usuário abrir não caem nesta instância invisível
      $x
    }
    # o Excel grava essas opções no perfil ao fechar: volta ao normal antes
    function Stop-App { $app.IgnoreRemoteRequests = $false; $app.AskToUpdateLinks = $true; $app.Quit() }
    function Test-Foreign { $app.Workbooks.Count -gt 0 }
    function Convert-File($src, $dst, $vars, $secret) {
      $wb = $null
      $app.DisplayAlerts = $false
      $app.AutomationSecurity = 3     # macros desligadas
      try {
        $missing = [Type]::Missing
        # O Suite também passa uma senha genérica no pacote quando o XLS não tem senha.
        # Algumas versões do Excel rejeitam esse valor antes de abrir a planilha.
        # Usa strings vazias explícitas para nunca mostrar um diálogo de senha oculto.
        try { $wb = $app.Workbooks.Open($src, 0, $true, $missing, $secret, $secret, $true) }
        catch {
          if (-not $secret) { throw }
          $wb = $app.Workbooks.Open($src, 0, $true, $missing, '', '', $true)
        }
        # Só a cópia para visualização fica sem senha; o XLS original nunca é salvo.
        $wb.SaveAs($dst, 51, '', '')    # xlOpenXMLWorkbook (.xlsx)
      } finally {
        if ($wb) { try { $wb.Close($false) } catch {} }
        try { $app.AutomationSecurity = 2; $app.DisplayAlerts = $true } catch {}
      }
    }
  PS
end

at_exit do
  OfficeConvert.stop_workers
  OfficeConvert.cleanup_cache
end
