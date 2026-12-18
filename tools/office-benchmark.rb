# Mede somente instâncias próprias e ocultas do Office, com os documentos de teste.
require "json"
require "tmpdir"
require_relative "../lib/office_convert"

report = {}
Dir.mktmpdir("sesuite-office-benchmark-") do |dir|
  %w[Word Excel].each do |name|
    next unless OfficeConvert.available?(name)
    ext = name == "Word" ? ".doc" : ".xls"
    source = File.join(dir, "teste#{ext}")
    FileUtils.cp(File.expand_path("fixtures/teste#{ext}", __dir__), source)
    script = <<~'PS'
      $ErrorActionPreference = 'Stop'
      #APP#
      $app = $null
      try {
        $beforeOffice = @(Get-Process -Name WINWORD,EXCEL -ErrorAction SilentlyContinue | ForEach-Object Id)
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $app = Start-App
        $startup = $clock.Elapsed.TotalSeconds
        $times = @()
        for ($i = 0; $i -lt 3; $i++) {
          $clock.Restart()
          Convert-File $env:BENCH_SOURCE "$($env:BENCH_DEST)\$i$($env:BENCH_EXT)" ([pscustomobject]@{}) ''
          $times += $clock.Elapsed.TotalSeconds
        }
        Start-Sleep -Seconds 5
        $office = @(Get-Process -Name $env:BENCH_PROCESS | Where-Object { $_.Id -notin $beforeOffice })
        if ($office.Count -ne 1) { throw 'Não foi possível isolar a memória da instância do teste.' }
        $office = $office[0]
        $hostProcess = Get-Process -Id $PID
        @{ startup_seconds=$startup; conversion_seconds=$times;
           office_working_set_mb=$office.WorkingSet64/1MB; office_private_mb=$office.PrivateMemorySize64/1MB;
           worker_working_set_mb=$hostProcess.WorkingSet64/1MB; worker_private_mb=$hostProcess.PrivateMemorySize64/1MB } |
          ConvertTo-Json | Set-Content -LiteralPath $env:BENCH_REPORT -Encoding UTF8
      } catch {
        @{ error=$_.Exception.ToString(); line=$_.InvocationInfo.ScriptLineNumber } |
          ConvertTo-Json | Set-Content -LiteralPath $env:BENCH_REPORT -Encoding UTF8
      } finally {
        if ($app) { Stop-App; [void][Runtime.InteropServices.Marshal]::ReleaseComObject($app) }
      }
    PS
    script.sub!("#APP#", name == "Word" ? OfficeConvert::WORD_PS : OfficeConvert::EXCEL_PS)
    path = File.join(dir, "#{name}.json")
    env = { "BENCH_SOURCE" => OfficeConvert.win(source), "BENCH_DEST" => OfficeConvert.win(dir),
            "BENCH_EXT" => OfficeConvert.target_ext(ext), "BENCH_REPORT" => OfficeConvert.win(path),
            "BENCH_PROCESS" => name == "Word" ? "WINWORD" : "EXCEL" }
    code = HiddenProcess.start("powershell.exe", "-NoProfile", "-NonInteractive", "-STA", "-EncodedCommand",
      [script.encode("UTF-16LE")].pack("m0"), env: env, wait: true, timeout: 90)
    raise "Falha no teste #{name} (#{code})" unless code.zero? && File.file?(path)
    report[name] = JSON.parse(File.read(path, encoding: "bom|utf-8"))
  end
end
puts JSON.pretty_generate(report)
