# Gera o executável do SE Suite WebViewer (versão Ruby) com OCRAN.
#
#   powershell -ExecutionPolicy Bypass -File .\build.ps1            # sem console (rubyw)
#   powershell -ExecutionPolicy Bypass -File .\build.ps1 -Console   # com console (mostra o log)
#
# Saída: dist\SE Suite WebViewer.exe — um único arquivo. Ao rodar, ele extrai o Ruby e os
# scripts numa pasta temporária; browser_data\, logs\ e config.json ficam AO LADO do .exe
# (se não houver config.json ao lado, usa o embutido).
# Requisito na máquina de destino: só o WebView2 Runtime (já vem no Windows 10/11).

param([switch]$Console, [string]$OutputPath = "dist\SE Suite WebViewer.exe")

$ErrorActionPreference = "Stop"
$ProjectRoot = Split-Path $PSScriptRoot -Parent
Set-Location $ProjectRoot
& "$PSScriptRoot\install-dependencies.ps1"
& "$PSScriptRoot\build-icon.ps1"

if (-not (Get-Command ruby -ErrorAction SilentlyContinue)) {
    throw "Ruby não encontrado no PATH (instale o RubyInstaller x64)."
}

if (-not (Test-Path "vendor\WebView2Loader.dll")) {
    Write-Host "vendor\WebView2Loader.dll ausente — baixando..."
    & "$PSScriptRoot\download.ps1"
    if (-not (Test-Path "vendor\WebView2Loader.dll")) { throw "Não foi possível obter WebView2Loader.dll." }
}

$ocran = Get-Command ocran -ErrorAction SilentlyContinue
if (-not $ocran) {
    Write-Host "Instalando a gem ocran..."
    gem install ocran --no-document
    if ($LASTEXITCODE -ne 0) { throw "Falha ao instalar a gem ocran." }
}

New-Item -ItemType Directory -Force dist | Out-Null
$exe = $OutputPath

$files = @("app.rb") +
    (Get-ChildItem lib -File -Recurse | ForEach-Object { $_.FullName.Substring($ProjectRoot.Length + 1) }) +
    @("vendor\WebView2Loader.dll", "icon.ico", "config.json", "release.json", "packaging\Update.ps1", "packaging\Common.ps1")
$files += Get-ChildItem edge-extension, firefox-extension -File | ForEach-Object { $_.FullName.Substring($ProjectRoot.Length + 1) }
if (Test-Path -LiteralPath 'vendor\SESuiteSessionHost.exe') { $files += 'vendor\SESuiteSessionHost.exe' }
if (Test-Path -LiteralPath 'vendor\SESuiteMCP.exe') { $files += 'vendor\SESuiteMCP.exe' }
if (Test-Path -LiteralPath 'vendor\SESuiteMCPLauncher.exe') { $files += 'vendor\SESuiteMCPLauncher.exe' }

# (o OCRAN não leva o fiddle.so-assembly.manifest; o app.rb o recria ao iniciar)
$opts = @("--icon", "icon.ico", "--output", $exe, "--no-lzma")
$opts += '--gem-all=pdf-reader,afm,hashery,ttfunk,Ascii85'
$metadata = Get-Content -LiteralPath 'release.json' -Raw -Encoding UTF8 | ConvertFrom-Json
$opts += @('--set-file-version', ($metadata.version + '.0'), '--set-product-version', ($metadata.version + '.0'),
    '--set-version-string', 'ProductName', 'SE Suite WebViewer',
    '--set-version-string', 'FileDescription', 'SE Suite WebViewer',
    '--set-version-string', 'CompanyName', 'SE Suite WebViewer',
    '--set-version-string', 'OriginalFilename', 'SE Suite WebViewer.exe', '--set-requested-execution-level', 'asInvoker')
if (-not $Console) { $opts += "--windows" }

Write-Host "Compilando $exe ..."
& ocran @files @opts
if ($LASTEXITCODE -ne 0) { throw "OCRAN falhou (código $LASTEXITCODE)." }

$size = [math]::Round((Get-Item $exe).Length / 1MB, 1)
Write-Host "Pronto: $exe ($size MB)"
