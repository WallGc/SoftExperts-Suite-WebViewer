# Exercita extracao, atualizacao, preservacao e rejeicoes sem tocar em HKCU/menu Iniciar.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\packaging\Common.ps1"
function Register-UserApp { throw 'Teste tentou gravar no registro.' }
function New-AppShortcuts { }
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('sesuite-installer-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot | Out-Null
$count = 0
function Assert([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
    $script:count++
}
function Make-Package([string]$Version, [string]$Repository = 'WallGc/SoftExperts-Suite-WebViewer') {
    $folder = Join-Path $testRoot ('payload-' + $Version)
    New-Item -ItemType Directory -Path (Join-Path $folder 'packaging'), (Join-Path $folder 'bin') -Force | Out-Null
    Write-Utf8 (Join-Path $folder 'release.json') (@{version=$Version; repository=$Repository; asset='SESuite-WebViewer-windows-x64.zip'} | ConvertTo-Json)
    foreach ($name in @('config.json', 'SE Suite WebViewer.exe', 'bin\sesuite-webviewer.exe', 'packaging\Update.ps1', 'packaging\Common.ps1', 'packaging\Uninstall.ps1')) {
        Write-Utf8 (Join-Path $folder $name) '{}'
    }
    $zip = Join-Path $testRoot ($Version + '.zip')
    Compress-Archive -Path (Join-Path $folder '*') -DestinationPath $zip
    return $zip
}
try {
    $install = Join-Path $testRoot 'installed'
    New-Item -ItemType Directory -Path $install | Out-Null
    $one = Make-Package '1.2.0'
    Assert ((Install-Package $one $install $false) -eq '1.2.0') 'Primeira instalacao falhou.'
    Assert ((Get-Content -LiteralPath (Join-Path $install 'current.txt') -Raw) -eq '1.2.0') 'Ponteiro inicial errado.'
    Write-Utf8 (Join-Path $install 'config.json') '{"custom":true}'
    Write-Utf8 (Join-Path $install 'site.local.json') '{"base_url":"https://suite.example.test/softexpert"}'
    Write-Utf8 (Join-Path $install 'config.local.json') '{"Log":false}'
    New-Item -ItemType Directory -Path (Join-Path $install 'browser_data') | Out-Null
    Write-Utf8 (Join-Path $install 'browser_data\session') 'keep'
    $two = Make-Package '1.3.0'
    Assert ((Install-Package $two $install $false '1.3.0' 'WallGc/SoftExperts-Suite-WebViewer') -eq '1.3.0') 'Atualizacao falhou.'
    Assert ((Get-Content -LiteralPath (Join-Path $install 'current.txt') -Raw) -eq '1.3.0') 'Ponteiro nao mudou.'
    Assert ((Get-Content -LiteralPath (Join-Path $install 'config.json') -Raw) -eq '{"custom":true}') 'Config sobrescrita.'
    Assert ((Read-Json (Join-Path $install 'site.local.json')).base_url -eq 'https://suite.example.test/softexpert') 'Endereco local sobrescrito.'
    Assert ((Read-Json (Join-Path $install 'config.local.json')).Log -eq $false) 'Preferencia local sobrescrita.'
    Assert ((Get-Content -LiteralPath (Join-Path $install 'browser_data\session') -Raw) -eq 'keep') 'Sessao perdida.'
    Assert (Test-Path -LiteralPath (Join-Path $install 'versions\1.2.0\SE Suite WebViewer.exe')) 'Versao em uso removida.'
    $rejected = $false
    try { Install-Package $two $install $false '9.9.9' | Out-Null } catch { $rejected = $true }
    Assert $rejected 'Versao divergente foi aceita.'
    $rejected = $false
    try { Install-Package $two $install $false '1.3.0' 'outro/repo' | Out-Null } catch { $rejected = $true }
    Assert $rejected 'Repositorio divergente foi aceito.'
    Assert ((Get-Content -LiteralPath (Join-Path $install 'current.txt') -Raw) -eq '1.3.0') 'Falha alterou a versao ativa.'
    $lock = Enter-InstallLock $install
    try {
        $rejected = $false
        try { $other = Enter-InstallLock $install; $other.Dispose() } catch { $rejected = $true }
        Assert $rejected 'Atualizacoes concorrentes foram aceitas.'
    } finally { $lock.Dispose() }
    $evil = Join-Path $testRoot 'traversal.zip'
    $zip = [IO.Compression.ZipFile]::Open($evil, [IO.Compression.ZipArchiveMode]::Create)
    try { [void]$zip.CreateEntry('../outside.txt') } finally { $zip.Dispose() }
    $rejected = $false
    try { Expand-CheckedPackage $evil (Join-Path $testRoot 'evil') } catch { $rejected = $true }
    Assert $rejected 'Zip traversal foi aceito.'
    Assert (-not (Test-Path -LiteralPath (Join-Path $testRoot 'outside.txt'))) 'Arquivo fora do destino.'
    $three = Make-Package '1.4.0'
    Assert ((Install-Package $three $install $false) -eq '1.4.0') 'Segunda atualizacao falhou.'
    Assert ((Get-Content -LiteralPath (Join-Path $install 'current.previous') -Raw) -eq '1.3.0') 'Backup da selecao nao foi atualizado.'
    # Opcoes escolhidas no assistente persistem nas atualizacoes (que nao informam opcoes).
    $four = Make-Package '1.4.1'
    Assert ((Install-Package $four $install $false '' '' @{ desktop_shortcut = $true }) -eq '1.4.1') 'Instalacao com opcoes falhou.'
    Assert ((Read-Json (Join-Path $install 'installation.json')).desktop_shortcut -eq $true) 'Opcao de atalho nao gravada.'
    $five = Make-Package '1.4.2'
    Assert ((Install-Package $five $install $false '1.4.2') -eq '1.4.2') 'Atualizacao apos opcoes falhou.'
    Assert ((Read-Json (Join-Path $install 'installation.json')).desktop_shortcut -eq $true) 'Atualizacao perdeu a opcao de atalho.'
    Assert ((Read-Json (Join-Path $install 'installation.json')).add_to_path -eq $false) 'PATH ativado sem registro.'
    $legacy = Join-Path $testRoot 'legacy-options'
    New-Item -ItemType Directory -Path $legacy | Out-Null
    Write-Utf8 (Join-Path $legacy 'installation.json') '{"app_id":"SESuiteWebViewer","registry":true,"installed":true}'
    Assert ((Get-InstallOptions $legacy $true $null).add_to_path -eq $true) 'Instalacao antiga perderia o PATH.'
    $rejected = $false
    try { Test-InstallRoot (Join-Path $testRoot 'payload-1.2.0') | Out-Null } catch { $rejected = $true }
    Assert $rejected 'Pasta ocupada aceita como destino.'
    Assert ((Test-InstallRoot $install) -ieq (Get-LongPath $install)) 'Instalacao existente recusada como destino.'
    $scripts = Join-Path $testRoot 'scripts'
    New-Item -ItemType Directory -Path $scripts | Out-Null
    foreach ($file in @('Install.ps1', 'Uninstall.ps1')) { Copy-Item -LiteralPath "$PSScriptRoot\..\packaging\$file" -Destination $scripts }
    $common = Get-Content -LiteralPath "$PSScriptRoot\..\packaging\Common.ps1" -Raw -Encoding UTF8
    Write-Utf8 (Join-Path $scripts 'Common.ps1') ($common + "`nfunction New-AppShortcuts { }`nfunction Remove-AppShortcuts { }`nfunction Register-UserApp { throw 'Registro real bloqueado no teste.' }`n")
    & "$scripts\Uninstall.ps1" -InstallRoot $install
    Assert (-not (Test-Path -LiteralPath (Join-Path $install 'versions'))) 'Desinstalacao nao removeu os binarios.'
    Assert ((Get-Content -LiteralPath (Join-Path $install 'config.json') -Raw) -eq '{"custom":true}') 'Desinstalacao perdeu a config.'
    & "$scripts\Install.ps1" -InstallRoot $install -PackagePath $three -NoRegistry
    Assert ((Get-Content -LiteralPath (Join-Path $install 'current.txt') -Raw) -eq '1.4.0') 'Reinstalacao na mesma pasta falhou.'
    Assert ((Get-Content -LiteralPath (Join-Path $install 'config.json') -Raw) -eq '{"custom":true}') 'Reinstalacao perdeu a config.'
    Assert ((Read-Json (Join-Path $install 'site.local.json')).base_url -eq 'https://suite.example.test/softexpert') 'Reinstalacao perdeu o endereco local.'
    Write-Host "OK: $count verificacoes do instalador. Nenhum registro ou atalho real foi alterado."
} finally {
    # testRoot e um filho exclusivo de TEMP criado por este processo.
    Remove-OwnedDirectory ([IO.Path]::GetTempPath()) $testRoot
}
