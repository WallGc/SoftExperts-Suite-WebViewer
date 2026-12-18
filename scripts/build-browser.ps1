param()
$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path $PSScriptRoot -Parent
Set-Location $ProjectRoot
& "$PSScriptRoot\build-icon.ps1"
if (-not (Get-Command ocran -ErrorAction SilentlyContinue)) {
    gem install ocran --no-document
    if ($LASTEXITCODE -ne 0) { throw 'Falha ao instalar ocran.' }
}
New-Item -ItemType Directory -Path vendor -Force | Out-Null
$metadata = Get-Content -LiteralPath 'release.json' -Raw -Encoding UTF8 | ConvertFrom-Json
$nativeOptions = @('--output', 'vendor\SESuiteSessionHost.exe', '--no-lzma', '--icon', 'icon.ico',
    '--set-file-version', ($metadata.version + '.0'), '--set-product-version', ($metadata.version + '.0'),
    '--set-version-string', 'ProductName', 'SE Suite WebViewer',
    '--set-version-string', 'FileDescription', 'SE Suite WebViewer - Session Host',
    '--set-version-string', 'CompanyName', 'SE Suite WebViewer', '--set-requested-execution-level', 'asInvoker')
& ocran lib\native\session_host.rb lib\session_bridge.rb lib\suite_site.rb @nativeOptions
if ($LASTEXITCODE -ne 0) { throw 'Falha ao gerar o componente de integracao.' }
$mcpOptions = @('--output', 'vendor\SESuiteMCP.exe', '--no-lzma', '--icon', 'icon.ico',
    '--set-file-version', ($metadata.version + '.0'), '--set-product-version', ($metadata.version + '.0'),
    '--set-version-string', 'ProductName', 'SE Suite WebViewer',
    '--set-version-string', 'FileDescription', 'SE Suite WebViewer - Local MCP', '--set-requested-execution-level', 'asInvoker')
& ocran lib\native\mcp_host.rb lib\mcp_server.rb lib\ai_bridge.rb @mcpOptions
if ($LASTEXITCODE -ne 0) { throw 'Falha ao gerar o conector MCP.' }
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
& $compiler /nologo /target:exe /platform:x64 /reference:System.Web.Extensions.dll /out:vendor\SESuiteMCPLauncher.exe packaging\MCPLauncher.cs
if ($LASTEXITCODE -ne 0) { throw 'Falha ao gerar o iniciador do conector MCP.' }
& "$PSScriptRoot\build.ps1" -OutputPath 'dist\SE Suite WebViewer-browser.exe'

$packagePath = Join-Path $ProjectRoot 'dist\Extensoes-Navegadores'
New-Item -ItemType Directory -Force $packagePath | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding($false)
foreach ($family in @('chromium', 'firefox')) {
    $folder = Join-Path $packagePath $family
    New-Item -ItemType Directory -Force $folder | Out-Null
    foreach ($name in @('background.js', 'cookies.js', 'popup.html', 'popup.js', 'icon.png')) {
        Copy-Item -LiteralPath (Join-Path $ProjectRoot "edge-extension\$name") -Destination (Join-Path $folder $name) -Force
    }
    $source = if ($family -eq 'firefox') { 'firefox-extension' } else { 'edge-extension' }
    Copy-Item -LiteralPath (Join-Path $ProjectRoot "$source\manifest.json") -Destination (Join-Path $folder 'manifest.json') -Force
    $label = if ($family -eq 'firefox') { 'Mozilla Firefox' } else { 'Navegador Chromium' }
    $config = @{ id = $family; label = $label } | ConvertTo-Json -Compress
    [System.IO.File]::WriteAllText((Join-Path $folder 'browser-config.js'), "globalThis.SESuiteBrowser = $config;`n", $utf8)
}
Copy-Item -LiteralPath 'browser-integration\LEIA-ME.txt' -Destination (Join-Path $packagePath 'LEIA-ME.txt') -Force
Compress-Archive -Path (Join-Path $packagePath 'firefox\*') -DestinationPath (Join-Path $packagePath 'firefox.zip') -Force
Copy-Item -LiteralPath (Join-Path $packagePath 'firefox.zip') -Destination (Join-Path $packagePath 'firefox-nao-assinado.xpi') -Force
Compress-Archive -Path (Join-Path $packagePath '*') -DestinationPath 'dist\Extensoes-Navegadores.zip' -Force
Write-Host 'Pronto. No app: Configuracoes > Extensao do navegador.'
