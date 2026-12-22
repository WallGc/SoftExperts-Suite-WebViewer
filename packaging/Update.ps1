param([Parameter(Mandatory = $true)][string]$InstallRoot, [switch]$Interactive, [switch]$Install, [string]$PreparedPackage = '')
. "$PSScriptRoot\Common.ps1"
$lock = $null
$download = $null
try {
    $installation = Get-Installation $InstallRoot
    try { $lock = Enter-InstallLock $InstallRoot } catch {
        if ($Interactive) { Show-AppMessage 'Outra instalacao ou atualizacao esta em andamento.' }
        exit 0
    }
    $current = (Get-Content -LiteralPath (Join-Path $InstallRoot 'current.txt') -Raw).Trim()
    Assert-Version $current
    $metadata = Read-Json (Join-Path $InstallRoot "versions\$current\release.json")
    Assert-Repository $metadata.repository
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $headers = @{ Accept = 'application/vnd.github+json'; 'User-Agent' = 'SESuiteWebViewer-Updater'; 'X-GitHub-Api-Version' = '2022-11-28' }
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$($metadata.repository)/releases/latest" -Headers $headers -TimeoutSec 30
    if ($release.draft -or $release.prerelease) { throw 'Release nao estavel.' }
    $version = $release.tag_name -creplace '^v', ''
    Assert-Version $version
    if ([version]$version -le [version]$current) {
        Write-Utf8 (Join-Path $InstallRoot 'update-status.json') (@{ version = $current; status = 'current'; checked_at = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json)
        if ($Interactive) { Show-AppMessage "Voce ja esta na versao mais recente ($current)." }
        exit 0
    }
    $asset = @($release.assets | Where-Object { $_.name -ceq $metadata.asset })
    $checksums = @($release.assets | Where-Object { $_.name -ceq ($metadata.asset + '.sha256') })
    if ($asset.Count -ne 1 -or $checksums.Count -ne 1) { throw 'Release sem pacote Windows ou SHA-256.' }
    $prefix = "https://github.com/$($metadata.repository)/releases/download/"
    foreach ($item in @($asset[0], $checksums[0])) {
        if (-not $item.browser_download_url.StartsWith($prefix, [StringComparison]::Ordinal)) { throw 'Endereco do pacote invalido.' }
    }
    Write-Utf8 (Join-Path $InstallRoot 'update-status.json') (@{ version = $version; status = 'available'; checked_at = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json)
    if (-not $Install) {
        if ($Interactive) { Show-AppMessage "A versao $version esta disponivel. Clique em Atualizar aplicativo na barra superior para escolher quando instalar." }
        exit 0
    }
    if (-not $Interactive) { throw 'A atualizacao exige confirmacao do usuario.' }
    if (-not (Confirm-AppUpdate $current $version)) { exit 0 }
    Write-Utf8 (Join-Path $InstallRoot 'update-status.json') (@{ version = $version; status = 'downloading'; checked_at = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json)
    $download = Join-Path $InstallRoot ('download-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $download | Out-Null
    $package = Join-Path $download 'package.zip'
    $checksum = Join-Path $download 'package.sha256'
    Invoke-WebRequest -UseBasicParsing -Uri $checksums[0].browser_download_url -OutFile $checksum -TimeoutSec 30
    $expected = (Get-Content -LiteralPath $checksum -Raw).Trim()
    if ($expected -notmatch '^[a-fA-F0-9]{64}$') { throw 'SHA-256 da release invalido.' }
    if ($PreparedPackage) {
        $preparedPath = [IO.Path]::GetFullPath($PreparedPackage)
        $preparedFolder = Split-Path $preparedPath -Parent
        $rootPath = [IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')
        if ((Split-Path $preparedFolder -Parent) -ine $rootPath -or (Split-Path $preparedFolder -Leaf) -notmatch '^download-[a-f0-9]+$') { throw 'Pacote preparado fora da pasta de download da instalacao.' }
        $package = $preparedPath
    } else {
        Invoke-WebRequest -UseBasicParsing -Uri $asset[0].browser_download_url -OutFile $package -TimeoutSec 600
    }
    if ((Get-FileHash -LiteralPath $package -Algorithm SHA256).Hash -ine $expected) { throw 'Falha na verificacao SHA-256. A versao atual foi preservada.' }
    if ($asset[0].digest -and $asset[0].digest -ine ('sha256:' + $expected)) { throw 'SHA-256 difere do digest publicado pelo GitHub.' }
    [void](Install-Package $package $InstallRoot ([bool]$installation.registry) $version $metadata.repository)
    Write-Utf8 (Join-Path $InstallRoot 'update-status.json') (@{ version = $version; status = 'ready'; checked_at = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json)
    if ($Interactive) { Show-AppMessage "Versao $version instalada. Feche todas as janelas do app e abra novamente para usa-la.`nAs configuracoes e a sessao foram preservadas." }
} catch {
    $message = $_.Exception.Message
    if (Test-Path -LiteralPath $InstallRoot) {
        Write-Utf8 (Join-Path $InstallRoot 'update-status.json') (@{ version = $version; status = 'error'; error = $message; checked_at = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json)
    }
    if ($Interactive) { Show-AppMessage "Nao foi possivel atualizar: $message" $true }
    exit 1
} finally {
    if ($download) { Remove-OwnedDirectory $InstallRoot $download }
    if ($lock) { $lock.Dispose() }
}
