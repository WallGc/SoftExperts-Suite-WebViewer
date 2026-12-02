param([string]$Destino = (Join-Path $env:LOCALAPPDATA 'SESuiteWebViewer\EdgeIntegration'))
$ErrorActionPreference = 'Stop'
$extensionTarget = Join-Path $Destino 'extensao'
$hostTarget = Join-Path $Destino 'host'
New-Item -ItemType Directory -Force $extensionTarget, $hostTarget | Out-Null
foreach ($name in @('manifest.json', 'background.js', 'cookies.js', 'popup.html', 'popup.js', 'icon.png')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "extensao\$name") -Destination (Join-Path $extensionTarget $name) -Force
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'host\SESuiteSessionHost.exe') -Destination (Join-Path $hostTarget 'SESuiteSessionHost.exe') -Force

$extensionManifest = Get-Content -LiteralPath (Join-Path $extensionTarget 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$sha = [System.Security.Cryptography.SHA256]::Create()
try { $hash = $sha.ComputeHash([Convert]::FromBase64String($extensionManifest.key)) }
finally { $sha.Dispose() }
$extensionId = -join ($hash[0..15] | ForEach-Object { [char](97 + ($_ -shr 4)); [char](97 + ($_ -band 15)) })
if ($extensionId -ne 'gapfabopabcfcmchliddpebbgfopfdoc') { throw 'Identidade da extensao inesperada.' }

$nativeManifest = @{
    name = 'com.sesuite.webviewer.session'
    description = 'SE Suite WebViewer - sessao SoftExpert'
    path = (Join-Path $hostTarget 'SESuiteSessionHost.exe')
    type = 'stdio'
    allowed_origins = @("chrome-extension://$extensionId/")
}
$manifestPath = Join-Path $hostTarget 'com.sesuite.webviewer.session.json'
$utf8 = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($manifestPath, ($nativeManifest | ConvertTo-Json -Depth 4), $utf8)
$registryPath = 'HKCU:\Software\Microsoft\Edge\NativeMessagingHosts\com.sesuite.webviewer.session'
New-Item -Path $registryPath -Force | Out-Null
Set-Item -Path $registryPath -Value $manifestPath

Write-Host 'Integracao local instalada para seu usuario (sem administrador).'
Write-Host 'No Edge: edge://extensions > Modo do desenvolvedor > Carregar sem compactacao.'
Write-Host 'Selecione esta pasta:'
Write-Host $extensionTarget
Write-Host 'Depois abra SE Suite WebViewer-edge.exe e o popup da extensao para verificar a conexao.'
