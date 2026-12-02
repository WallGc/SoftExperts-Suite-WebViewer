# Converte formatos antigos do Office usando o Word/Excel instalados na máquina (automação COM,
# sem janela), para o leitor do app conseguir exibir:
#   .doc/.rtf/.dot -> .pdf  (Word; fidelidade total, campos DOCVARIABLE preenchidos com o .exp)
#   .xls/.xlt      -> .xlsx (Excel; exibido pelo leitor de planilhas do app)
# Roda via PowerShell (sem gems). Usa uma instância própria do Word/Excel e fecha ao terminar.

require "json"
require "open3"
require "tmpdir"
begin
  require "win32/registry" # carregado ao iniciar para o OCRAN empacotar
rescue LoadError
  nil
end

module OfficeConvert
  WORD_EXTS = %w[.doc .dot .rtf .wpd].freeze
  EXCEL_EXTS = %w[.xls .xlt].freeze
  TIMEOUT = 90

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
    vars_file = File.join(File.dirname(src), "vars.json")
    File.write(vars_file, JSON.generate(vars.reject { |k, _| k != k.upcase }), encoding: "UTF-8")
    env = { "HC_SRC" => win(src), "HC_DST" => win(dst), "HC_VARS" => win(vars_file), "HC_PWD" => password.to_s }
    script = app == "Word" ? WORD_PS : EXCEL_PS
    out, err, st = run_ps(script, env)
    raise "#{app} não converteu: #{(err.to_s + out.to_s).strip.lines.last(3).join(' ').strip[0, 300]}" unless st&.success? && File.exist?(dst)
    dst
  ensure
    File.delete(vars_file) if vars_file && File.exist?(vars_file)
  end

  def win(path) = path.tr("/", "\\")

  def run_ps(script, env)
    cmd = ["powershell", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", script]
    Open3.popen3(env, *cmd) do |stdin, stdout, stderr, thr|
      stdin.close
      out_t = Thread.new { stdout.read }
      err_t = Thread.new { stderr.read }
      unless thr.join(TIMEOUT)
        Process.kill("KILL", thr.pid) rescue nil
        return ["", "tempo esgotado (#{TIMEOUT}s)", nil]
      end
      [out_t.value, err_t.value, thr.value]
    end
  end

  WORD_PS = <<~'PS'
    $ErrorActionPreference = 'Stop'
    $word = $null; $doc = $null
    try {
      $word = New-Object -ComObject Word.Application
      $word.Visible = $false
      $word.DisplayAlerts = 0
      $word.AutomationSecurity = 3   # macros desligadas
      $pwd = $env:HC_PWD
      $missing = [Type]::Missing
      # Open(FileName, ConfirmConversions, ReadOnly, AddToRecentFiles, PasswordDocument, PasswordTemplate,
      #      Revert, WritePasswordDocument, WritePasswordTemplate, Format, Encoding, Visible)
      if ($pwd) {
        $doc = $word.Documents.Open($env:HC_SRC, $false, $true, $false, $pwd, $pwd, $false, $pwd, $pwd, $missing, $missing, $false)
      } else {
        $doc = $word.Documents.Open($env:HC_SRC, $false, $true, $false, $missing, $missing, $false, $missing, $missing, $missing, $missing, $false)
      }
      $vars = Get-Content -Raw -Encoding UTF8 $env:HC_VARS | ConvertFrom-Json
      foreach ($p in $vars.PSObject.Properties) {
        try { $doc.Variables.Item($p.Name).Value = [string]$p.Value } catch { try { [void]$doc.Variables.Add($p.Name, [string]$p.Value) } catch {} }
      }
      # atualiza campos em todas as partes (corpo, cabeçalhos, rodapés, caixas de texto)
      foreach ($story in $doc.StoryRanges) {
        $r = $story
        while ($r -ne $null) { try { [void]$r.Fields.Update() } catch {}; $r = $r.NextStoryRange }
      }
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
