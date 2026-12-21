# OCR local de páginas de PDF com os recursos do próprio Windows (Windows.Data.Pdf e
# Windows.Media.Ocr). Nada é enviado para fora da máquina.
require "fileutils"
require "json"
require "tmpdir"
require_relative "hidden_process"

module PdfOcr
  class Unavailable < StandardError; end
  # Abaixo do limite de 60 s que alguns clientes MCP aplicam a cada chamada.
  BUDGET = 35
  module_function

  # pages: números a partir de 1. Devolve { página => texto }; as que não couberem em
  # `budget` ficam de fora para a próxima chamada. Ao menos uma página é processada.
  def recognize(path, pages, budget: BUDGET)
    dir = Dir.mktmpdir("sesuite-ocr-")
    code = HiddenProcess.start("powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
      "-EncodedCommand", [SCRIPT.encode("UTF-16LE")].pack("m0"), wait: true, timeout: budget + 15,
      env: { "OCR_PDF" => File.expand_path(path).tr("/", "\\"), "OCR_DIR" => File.expand_path(dir).tr("/", "\\"),
             "OCR_PAGES" => pages.join(","), "OCR_BUDGET" => budget.to_s })
    result = pages.each_with_object({}) do |number, texts|
      file = File.join(dir, "#{number}.json")
      texts[number] = layout(JSON.parse(File.read(file, encoding: "bom|utf-8"))) if File.file?(file)
    end
    raise Unavailable, "OCR do Windows indisponível (código #{code})" if result.empty?
    result
  rescue SystemCallError, RuntimeError, JSON::ParserError => error
    raise Unavailable, error.message
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # O OCR devolve colunas de tabela como linhas separadas. Reagrupa as palavras pela altura
  # e separa as colunas com tabulação, para cada valor continuar ao lado do seu parâmetro.
  # words: [[texto, x, y, largura, altura], ...]
  def layout(words)
    rows = []
    words.sort_by { |word| word[2] + word[4] / 2.0 }.each do |word|
      center = word[2] + word[4] / 2.0
      row = rows.last
      if row && (center - row[:center]).abs < [row[:height], word[4]].max * 0.5
        row[:words] << word
        size = row[:words].size
        row[:center] += (center - row[:center]) / size
        row[:height] += (word[4] - row[:height]) / size.to_f
      else
        rows << { center: center, height: word[4].to_f, words: [word] }
      end
    end
    rows.map do |row|
      previous = nil
      row[:words].sort_by { |word| word[1] }.each_with_object(+"") do |word, line|
        line << (word[1] - previous > row[:height] * 1.5 ? "\t" : " ") if previous
        line << word[0].to_s
        previous = word[1] + word[3]
      end
    end.join("\n")
  end

  SCRIPT = <<~'PS'
    $ErrorActionPreference = 'Stop'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    [void][Windows.Storage.StorageFile, Windows.Storage, ContentType=WindowsRuntime]
    [void][Windows.Storage.Streams.InMemoryRandomAccessStream, Windows.Storage.Streams, ContentType=WindowsRuntime]
    [void][Windows.Data.Pdf.PdfDocument, Windows.Data.Pdf, ContentType=WindowsRuntime]
    [void][Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics, ContentType=WindowsRuntime]
    [void][Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType=WindowsRuntime]
    $methods = [WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 }
    $operation = $methods | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
    $action = $methods | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction' } | Select-Object -First 1
    function Wait-Operation($value, [Type]$type) {
      $task = $operation.MakeGenericMethod($type).Invoke($null, @($value)); $task.GetAwaiter().GetResult()
    }
    function Wait-Action($value) { [void]$action.Invoke($null, @($value)).GetAwaiter().GetResult() }

    $language = [Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages |
      Sort-Object { if ($_.LanguageTag -eq 'pt-BR') { 0 } elseif ($_.LanguageTag -like 'pt*') { 1 } else { 2 } } | Select-Object -First 1
    if (-not $language) { exit 3 }
    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($language)
    if (-not $engine) { exit 3 }
    $file = Wait-Operation ([Windows.Storage.StorageFile]::GetFileFromPathAsync($env:OCR_PDF)) ([Windows.Storage.StorageFile])
    $pdf = Wait-Operation ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file)) ([Windows.Data.Pdf.PdfDocument])
    $limit = [Math]::Min(4000, [Windows.Media.Ocr.OcrEngine]::MaxImageDimension)
    $utf8 = New-Object Text.UTF8Encoding $false
    $done = 0
    foreach ($number in $env:OCR_PAGES.Split(',')) {
      if ($done -gt 0 -and $clock.Elapsed.TotalSeconds -gt [int]$env:OCR_BUDGET) { break }
      $words = New-Object Collections.ArrayList
      $page = $pdf.GetPage([uint32]([int]$number - 1))
      $stream = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
      $bitmap = $null
      try {
        # 3x = cerca de 288 dpi, suficiente para letra pequena de tabela
        $scale = [Math]::Min(3, $limit / [Math]::Max($page.Size.Width, $page.Size.Height))
        $options = New-Object Windows.Data.Pdf.PdfPageRenderOptions
        $options.DestinationWidth = [uint32][Math]::Max(1, [Math]::Floor($page.Size.Width * $scale))
        $options.DestinationHeight = [uint32][Math]::Max(1, [Math]::Floor($page.Size.Height * $scale))
        Wait-Action ($page.RenderToStreamAsync($stream, $options))
        $decoder = Wait-Operation ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $bitmap = Wait-Operation ($decoder.GetSoftwareBitmapAsync([Windows.Graphics.Imaging.BitmapPixelFormat]::Bgra8, [Windows.Graphics.Imaging.BitmapAlphaMode]::Premultiplied)) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $found = Wait-Operation ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
        foreach ($line in $found.Lines) {
          foreach ($word in $line.Words) {
            $box = $word.BoundingRect
            [void]$words.Add(@($word.Text, [int]$box.X, [int]$box.Y, [int]$box.Width, [int]$box.Height))
          }
        }
      } finally {
        if ($bitmap) { $bitmap.Dispose() }
        $stream.Dispose(); $page.Dispose()
      }
      $json = if ($words.Count) { ConvertTo-Json -InputObject $words.ToArray() -Compress -Depth 3 } else { '[]' }
      [IO.File]::WriteAllText("$env:OCR_DIR\$number.json", $json, $utf8)
      $done++
    }
  PS
end
