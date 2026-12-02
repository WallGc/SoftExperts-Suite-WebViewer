param([string]$Repository = '', [string]$Version = '', [switch]$Force)
$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path $PSScriptRoot -Parent
. "$ProjectRoot\packaging\Common.ps1"
$metadata = Read-Json (Join-Path $ProjectRoot 'release.json')
if ($Repository) { $metadata.repository = $Repository }
if ($Version) { $metadata.version = $Version.TrimStart('v') }
Assert-Version $metadata.version
Assert-Repository $metadata.repository
foreach ($file in @('edge-extension\manifest.json', 'firefox-extension\manifest.json')) {
    if ((Read-Json (Join-Path $ProjectRoot $file)).version -ne $metadata.version) { throw "Atualize a versao em $file para $($metadata.version)." }
}
$bridgeSource = Get-Content -LiteralPath (Join-Path $ProjectRoot 'lib\session_bridge.rb') -Raw -Encoding UTF8
if ($bridgeSource -notmatch ('EXTENSION_VERSION = "' + [regex]::Escape($metadata.version) + '"')) { throw 'Atualize EXTENSION_VERSION em lib/session_bridge.rb.' }

# Build isolado para nao reescrever metadados ou artefatos de desenvolvimento.
$build = Join-Path $ProjectRoot ('dist\build-' + [guid]::NewGuid().ToString('N'))
$source = Join-Path $build 'source'
$payload = Join-Path $build 'payload'
$bootstrap = Join-Path $build 'setup'
New-Item -ItemType Directory -Path $source, $payload, $bootstrap -Force | Out-Null
foreach ($folder in @('assets', 'lib', 'scripts', 'packaging', 'edge-extension', 'firefox-extension', 'browser-integration')) {
    Copy-Item -LiteralPath (Join-Path $ProjectRoot $folder) -Destination $source -Recurse
}
foreach ($file in @('app.rb', 'config.json', 'icon.ico')) { Copy-Item -LiteralPath (Join-Path $ProjectRoot $file) -Destination $source }
New-Item -ItemType Directory -Path (Join-Path $source 'vendor') | Out-Null
$loader = Join-Path $ProjectRoot 'vendor\WebView2Loader.dll'
if (Test-Path -LiteralPath $loader) { Copy-Item -LiteralPath $loader -Destination (Join-Path $source 'vendor') }
Write-Utf8 (Join-Path $source 'release.json') ($metadata | ConvertTo-Json)
& "$source\scripts\build-browser.ps1"
if ($LASTEXITCODE -ne 0) { throw 'Build dos executaveis falhou.' }

Copy-Item -LiteralPath (Join-Path $source 'dist\SE Suite WebViewer-browser.exe') -Destination (Join-Path $payload 'SE Suite WebViewer.exe')
foreach ($file in @('release.json', 'config.json', 'icon.ico')) { Copy-Item -LiteralPath (Join-Path $source $file) -Destination $payload }
Copy-Item -LiteralPath (Join-Path $source 'packaging') -Destination $payload -Recurse
New-Item -ItemType Directory -Path (Join-Path $payload 'bin') | Out-Null
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler)) { throw 'Compilador do .NET Framework nao encontrado.' }
$launcherPath = Join-Path $source 'packaging\Launcher.cs'
$launcherText = [IO.File]::ReadAllText($launcherPath)
$launcherText = $launcherText.Replace('[assembly: AssemblyVersion("1.0.0.0")]', ('[assembly: AssemblyVersion("{0}.0")]' -f $metadata.version))
Write-Utf8 $launcherPath $launcherText
& $compiler /nologo /target:winexe /platform:x64 /reference:System.Windows.Forms.dll "/win32icon:$source\icon.ico" "/out:$payload\bin\sesuite-webviewer.exe" "$source\packaging\Launcher.cs"
if ($LASTEXITCODE -ne 0) { throw 'Falha ao compilar o launcher.' }

$out = Join-Path $ProjectRoot ('dist\release-' + $metadata.version)
New-Item -ItemType Directory -Path $out -Force | Out-Null
$zip = Join-Path $out $metadata.asset
if ((Test-Path -LiteralPath $zip) -and -not $Force) { throw "Release ja gerada em $out. Use -Force para repetir o build local." }
Compress-Archive -Path (Join-Path $payload '*') -DestinationPath $zip -Force
Write-Utf8 ($zip + '.sha256') (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
Copy-Item -LiteralPath (Join-Path $source 'dist\Extensoes-Navegadores.zip') -Destination $out
New-Item -ItemType Directory -Path (Join-Path $bootstrap 'packaging'), (Join-Path $bootstrap 'lib') -Force | Out-Null
foreach ($file in @('setup.rb', 'Install.ps1', 'Common.ps1')) { Copy-Item -LiteralPath (Join-Path $ProjectRoot "packaging\$file") -Destination (Join-Path $bootstrap 'packaging') }
Copy-Item -LiteralPath (Join-Path $ProjectRoot 'lib\hidden_process.rb') -Destination (Join-Path $bootstrap 'lib')
Copy-Item -LiteralPath $zip -Destination (Join-Path $bootstrap 'packaging\payload.zip')
Push-Location $bootstrap
try {
    & ocran packaging/setup.rb lib/hidden_process.rb packaging/Install.ps1 packaging/Common.ps1 packaging/payload.zip --windows --no-lzma --icon "$source\icon.ico" --set-requested-execution-level asInvoker --set-file-version ($metadata.version + '.0') --set-version-string ProductName 'SE Suite WebViewer' --set-version-string FileDescription 'SE Suite WebViewer - Setup' --set-version-string CompanyName 'SE Suite WebViewer' --output (Join-Path $out 'SESuite-WebViewer-Setup.exe')
    if ($LASTEXITCODE -ne 0) { throw 'Falha ao gerar o instalador.' }
} finally { Pop-Location }
Write-Host "Release pronta: $out"
