# Executa o atualizador real com respostas GitHub simuladas e atalhos/registro desativados.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\packaging\Common.ps1"
function Confirm-AppUpdate { param($Current, $Version); $global:sesuiteConfirmations++; return $global:sesuiteConsent }
function Show-AppMessage { param($Message, $Error); $global:sesuiteMessages += $Message }
function Register-UserApp { throw 'Teste tentou gravar no registro.' }
function New-AppShortcuts { }
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('sesuite-updater-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot | Out-Null
$count = 0
function Assert([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
    $script:count++
}
function Package([string]$Version) {
    $folder = Join-Path $testRoot ('payload-' + $Version)
    New-Item -ItemType Directory -Path (Join-Path $folder 'packaging'), (Join-Path $folder 'bin') -Force | Out-Null
    Write-Utf8 (Join-Path $folder 'release.json') (@{ version=$Version; repository='WallGc/SoftExperts-Suite-WebViewer'; asset='SESuite-WebViewer-windows-x64.zip' } | ConvertTo-Json)
    foreach ($file in @('config.json', 'SE Suite WebViewer.exe', 'bin\sesuite-webviewer.exe', 'packaging\Update.ps1', 'packaging\Common.ps1', 'packaging\Uninstall.ps1')) { Write-Utf8 (Join-Path $folder $file) '{}' }
    $zip = Join-Path $testRoot ($Version + '.zip')
    Compress-Archive -Path (Join-Path $folder '*') -DestinationPath $zip
    return $zip
}
function Invoke-RestMethod {
    param($Uri, $Headers, $TimeoutSec)
    Assert ($Uri -eq 'https://api.github.com/repos/WallGc/SoftExperts-Suite-WebViewer/releases/latest') 'Endpoint inesperado.'
    return $global:sesuiteReleaseFixture
}
function Invoke-WebRequest {
    param([switch]$UseBasicParsing, $Uri, $OutFile, $TimeoutSec)
    $global:sesuiteDownloads++
    if ($Uri.EndsWith('.sha256')) { Write-Utf8 $OutFile $global:sesuiteHashFixture }
    else { Copy-Item -LiteralPath $global:sesuiteNextPackage -Destination $OutFile }
}
try {
    $initial = Package '1.2.0'
    $global:sesuiteNextPackage = Package '1.3.0'
    $scripts = Join-Path $testRoot 'scripts'
    New-Item -ItemType Directory -Path $scripts | Out-Null
    Copy-Item -LiteralPath "$PSScriptRoot\..\packaging\Update.ps1" -Destination $scripts
    $common = Get-Content -LiteralPath "$PSScriptRoot\..\packaging\Common.ps1" -Raw -Encoding UTF8
    # Alteracao restrita a copia de teste: mantem o codigo do atualizador intacto.
    Write-Utf8 (Join-Path $scripts 'Common.ps1') ($common + "`nfunction New-AppShortcuts { }`nfunction Confirm-AppUpdate { param(`$Current, `$Version); `$global:sesuiteConfirmations++; return `$global:sesuiteConsent }`nfunction Show-AppMessage { param(`$Message, `$Error); `$global:sesuiteMessages += `$Message }`nfunction Register-UserApp { throw 'Registro real bloqueado no teste.' }`n")
    foreach ($scenario in @('check-only', 'manual-check', 'declined', 'unconfirmed', 'success', 'prepared-success', 'prepared-outside', 'checksum', 'older', 'prerelease', 'url', 'package-version')) {
        $root = Join-Path $testRoot $scenario
        New-Item -ItemType Directory -Path $root | Out-Null
        [void](Install-Package $initial $root $false)
        Write-Utf8 (Join-Path $root 'config.json') '{"custom":true}'
        $global:sesuiteDownloads = 0
        $global:sesuiteConfirmations = 0
        $global:sesuiteMessages = @()
        $global:sesuiteConsent = $scenario -ne 'declined'
        $global:sesuiteHashFixture = (Get-FileHash -LiteralPath $global:sesuiteNextPackage -Algorithm SHA256).Hash
        $prefix = 'https://github.com/WallGc/SoftExperts-Suite-WebViewer/releases/download/v1.3.0/'
        $global:sesuiteReleaseFixture = [pscustomobject]@{ tag_name='v1.3.0'; draft=$false; prerelease=$false; assets=@(
            [pscustomobject]@{ name='SESuite-WebViewer-windows-x64.zip'; browser_download_url=($prefix+'SESuite-WebViewer-windows-x64.zip'); digest=('sha256:'+$global:sesuiteHashFixture) },
            [pscustomobject]@{ name='SESuite-WebViewer-windows-x64.zip.sha256'; browser_download_url=($prefix+'SESuite-WebViewer-windows-x64.zip.sha256') }
        ) }
        switch ($scenario) {
            checksum { $global:sesuiteHashFixture = '0' * 64 }
            older { $global:sesuiteReleaseFixture.tag_name = 'v1.1.0' }
            prerelease { $global:sesuiteReleaseFixture.prerelease = $true }
            url { $global:sesuiteReleaseFixture.assets[0].browser_download_url = 'https://example.org/other.zip' }
            package-version { $global:sesuiteReleaseFixture.tag_name = 'v1.4.0' }
        }
        if ($scenario -eq 'prepared-success') {
            $preparedFolder = Join-Path $root 'download-abcd'
            New-Item -ItemType Directory -Path $preparedFolder | Out-Null
            $preparedPackage = Join-Path $preparedFolder 'app.zip'
            Copy-Item -LiteralPath $global:sesuiteNextPackage -Destination $preparedPackage
            & "$scripts\Update.ps1" -InstallRoot $root -Install -Interactive -PreparedPackage $preparedPackage
        }
        elseif ($scenario -eq 'prepared-outside') { & "$scripts\Update.ps1" -InstallRoot $root -Install -Interactive -PreparedPackage $global:sesuiteNextPackage }
        elseif ($scenario -eq 'check-only') { & "$scripts\Update.ps1" -InstallRoot $root }
        elseif ($scenario -eq 'manual-check') { & "$scripts\Update.ps1" -InstallRoot $root -Interactive }
        elseif ($scenario -eq 'unconfirmed') { & "$scripts\Update.ps1" -InstallRoot $root -Install }
        else { & "$scripts\Update.ps1" -InstallRoot $root -Install -Interactive }
        $selected = (Get-Content -LiteralPath (Join-Path $root 'current.txt') -Raw).Trim()
        $statusPath = Join-Path $root 'update-status.json'
        $details = if (Test-Path -LiteralPath $statusPath) { Get-Content -LiteralPath $statusPath -Raw } else { 'sem status' }
        Assert ($selected -eq $(if ($scenario -in @('success', 'prepared-success')) { '1.3.0' } else { '1.2.0' })) "Selecao incorreta no cenario $scenario. $details"
        Assert ((Get-Content -LiteralPath (Join-Path $root 'config.json') -Raw) -eq '{"custom":true}') "Config perdida: $scenario"
        if ($scenario -in @('check-only', 'manual-check', 'declined', 'unconfirmed')) {
            Assert ($global:sesuiteDownloads -eq 0) "Download sem consentimento: $scenario"
            Assert ($global:sesuiteConfirmations -eq $(if ($scenario -eq 'declined') { 1 } else { 0 })) "Confirmacao incorreta: $scenario"
            Assert ((Read-Json $statusPath).status -eq $(if ($scenario -eq 'unconfirmed') { 'error' } else { 'available' })) "Status incorreto: $scenario"
        }
        elseif ($scenario -eq 'older') { Assert ($global:sesuiteDownloads -eq 0) 'Downgrade fez download.' }
        elseif ($scenario -in @('success', 'prepared-success')) {
            Assert ($global:sesuiteConfirmations -eq 1) 'Instalacao sem confirmacao.'
            Assert ((Read-Json $statusPath).status -eq 'ready') 'Conclusao nao comunicada.'
            if ($scenario -eq 'prepared-success') { Assert ($global:sesuiteDownloads -eq 1) 'Pacote preparado foi baixado novamente.' }
        }
        elseif ($scenario -ne 'success') {
            Assert ((Read-Json (Join-Path $root 'update-status.json')).status -eq 'error') "Erro nao registrado: $scenario"
        }
    }
    Write-Host "OK: $count verificacoes do atualizador, sem rede, registro ou atalhos reais."
} finally { Remove-OwnedDirectory ([IO.Path]::GetTempPath()) $testRoot }
exit 0 # cenários negativos do atualizador não devem vazar LASTEXITCODE=1 para o chamador
