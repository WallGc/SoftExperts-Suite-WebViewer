# Prepara documentos do Office usando o Word/Excel instalados na máquina (automação COM,
# sem janela), para o leitor do app conseguir exibir:
#   Word -> .pdf (preserva paginação e margens; campos DOCVARIABLE preenchidos com o .exp)
#   .xls/.xlt      -> .xlsx (Excel; exibido pelo leitor de planilhas do app)
# Roda via PowerShell (sem gems). Usa uma instância própria do Word/Excel e fecha ao terminar.

require "json"
require "digest/sha2"
require "fileutils"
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
    return convert_word_cached(src, dst, vars, password) if app == "Word"
    convert_file(src, dst, vars, password, app)
  end

  def convert_word_cached(src, dst, vars, password)
    key = Digest::SHA256.hexdigest(Digest::SHA256.file(src).hexdigest + JSON.generate(vars.sort.to_h) + password.to_s)
    lock = @cache_guard.synchronize { @cache_locks[key] ||= Mutex.new }
    lock.synchronize do
      hit = @cache_guard.synchronize do
        cached = @cache_root && File.join(@cache_root, "#{key}.pdf")
        if cached && File.file?(cached)
          FileUtils.cp(cached, dst)
          true
        end
      end
      return dst if hit
      convert_file(src, dst, vars, password, "Word")
      begin
        @cache_guard.synchronize do
          size = File.size(dst)
          if size <= CACHE_LIMIT
            @cache_root ||= Dir.mktmpdir("sesuite-office-cache-")
            # Cache privado deste processo, com descarte das prévias mais antigas.
            files = Dir[File.join(@cache_root, "*.pdf")]
            total = files.sum { |file| File.size(file) }
            files.sort_by { |file| File.mtime(file) }.each do |file|
              break if total + size <= CACHE_LIMIT
              total -= File.size(file)
              File.delete(file)
            end
            FileUtils.cp(dst, File.join(@cache_root, "#{key}.pdf"))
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
    vars_file = "#{src}.vars.json"
    File.write(vars_file, JSON.generate(vars.reject { |k, _| k != k.upcase }), encoding: "UTF-8")
    env = { "HC_SRC" => win(src), "HC_DST" => win(dst), "HC_VARS" => win(vars_file), "HC_PWD" => password.to_s }
    script = app == "Word" ? WORD_PS : EXCEL_PS
    out, err, st = run_ps(script, env)
    raise "#{app} não converteu: #{(err.to_s + out.to_s).strip.lines.first(3).join(' ').strip[0, 300]}" unless st == 0 && File.file?(dst) && File.size(dst).positive?
    dst
  ensure
    File.delete(vars_file) if vars_file && File.exist?(vars_file)
  end

  def win(path) = path.tr("/", "\\")

  def run_ps(script, env)
    Dir.mktmpdir("sesuite-office-") do |dir|
      output = File.join(dir, "output.txt")
      error = File.join(dir, "error.txt")
      wrapped = "try { & {\n#{script}\n} | Out-File -Encoding utf8 -LiteralPath $env:HC_OUT; exit 0 } " \
                "catch { $_.Exception.ToString() | Out-File -Encoding utf8 -LiteralPath $env:HC_ERR; exit 1 }"
      encoded = [wrapped.encode("UTF-16LE")].pack("m0")
      code = HiddenProcess.start("powershell.exe", "-NoProfile", "-NonInteractive", "-STA", "-ExecutionPolicy", "Bypass",
        "-EncodedCommand", encoded, wait: true, timeout: TIMEOUT, env: env.merge("HC_OUT" => win(output), "HC_ERR" => win(error)))
      [File.file?(output) ? File.read(output, encoding: "bom|utf-8") : "",
       File.file?(error) ? File.read(error, encoding: "bom|utf-8") : "", code]
    end
  end

  WORD_PS = <<~'PS'
    $ErrorActionPreference = 'Stop'
    $word = $null; $doc = $null
    try {
      $word = New-Object -ComObject Word.Application
      $word.Visible = $false
      $word.ScreenUpdating = $false
      $word.DisplayAlerts = 0
      $word.AutomationSecurity = 3   # macros desligadas
      $pwd = [string]$env:HC_PWD
      $missing = [Type]::Missing
      # Open(FileName, ConfirmConversions, ReadOnly, AddToRecentFiles, PasswordDocument, PasswordTemplate,
      #      Revert, WritePasswordDocument, WritePasswordTemplate, Format, Encoding, Visible)
      # Senha vazia explícita evita um diálogo invisível em documentos protegidos.
      $doc = $word.Documents.Open($env:HC_SRC, $false, $true, $false, $pwd, $pwd, $false, $pwd, $pwd, $missing, $missing, $false)
      $vars = Get-Content -Raw -Encoding UTF8 $env:HC_VARS | ConvertFrom-Json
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
      $doc.ExportAsFixedFormat($env:HC_DST, 17)   # wdExportFormatPDF
      'ok'
    } finally {
      # sem argumentos: no PowerShell, Close(0)/Quit(0) do Word exigem [ref] e falham (o Word ficaria aberto)
      if ($doc) { try { $doc.Saved = $true; $doc.Close() } catch {} }
      if ($word) {
        # só encerra se não houver outro documento nesta instância (nunca fecha arquivo do usuário)
        try { if ($word.Documents.Count -eq 0) { $word.Quit() } } catch {}
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($word)
      }
    }
  PS

  EXCEL_PS = <<~'PS'
    $ErrorActionPreference = 'Stop'
    $xl = $null; $wb = $null
    try {
      $xl = New-Object -ComObject Excel.Application
      $xl.Visible = $false
      $xl.DisplayAlerts = $false
      $xl.AutomationSecurity = 3     # macros desligadas
      $xl.AskToUpdateLinks = $false
      $xl.IgnoreRemoteRequests = $true # planilhas que o usuário abrir não caem nesta instância invisível
      $pwd = $env:HC_PWD
      $missing = [Type]::Missing
      # Open(FileName, UpdateLinks, ReadOnly, Format, Password, WriteResPassword, IgnoreReadOnlyRecommended)
      if ($pwd) { $wb = $xl.Workbooks.Open($env:HC_SRC, 0, $true, $missing, $pwd, $pwd, $true) }
      else      { $wb = $xl.Workbooks.Open($env:HC_SRC, 0, $true, $missing, $missing, $missing, $true) }
      $wb.SaveAs($env:HC_DST, 51)    # xlOpenXMLWorkbook (.xlsx)
      'ok'
    } finally {
      if ($wb) { try { $wb.Close($false) } catch {} }
      if ($xl) {
        # só encerra se não houver outra pasta aberta nesta instância (nunca fecha arquivo do usuário)
        # (IgnoreRemoteRequests volta a false sempre: o Excel grava essa opção no perfil ao fechar)
        try { $xl.IgnoreRemoteRequests = $false } catch {}
        try { if ($xl.Workbooks.Count -eq 0) { $xl.Quit() } } catch {}
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($xl)
      }
    }
  PS
end

at_exit { OfficeConvert.cleanup_cache }
