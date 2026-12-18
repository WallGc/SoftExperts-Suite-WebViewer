param([Parameter(Mandatory = $true)][string]$InstallRoot, [switch]$Interactive)
. "$PSScriptRoot\Common.ps1"
$lock = $null
try {
    $installation = Get-Installation $InstallRoot
    if ($Interactive) {
        Add-Type -AssemblyName System.Windows.Forms
        if ([Windows.Forms.MessageBox]::Show('Remover o aplicativo? Configuracoes, sessoes e logs serao mantidos. Antes de continuar, encerre o aplicativo em Sair, no menu do icone da bandeja.', $script:AppName, 'YesNo', 'Question') -ne 'Yes') { exit 0 }
    }
    $lock = Enter-InstallLock $InstallRoot
    # Verifica todos os executaveis antes de remover qualquer arquivo da versao.
    foreach ($folder in @('versions', 'bin')) {
        $path = Join-Path $InstallRoot $folder
        if (Test-Path -LiteralPath $path) {
            foreach ($file in (Get-ChildItem -LiteralPath $path -Recurse -File -Filter '*.exe')) {
                try { $handle = [IO.File]::Open($file.FullName, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None); $handle.Dispose() }
                catch { throw 'Encerre o aplicativo em Sair, no menu do icone da bandeja, e tente novamente.' }
            }
        }
    }
    Remove-OwnedDirectory $InstallRoot (Join-Path $InstallRoot 'versions')
    Remove-OwnedDirectory $InstallRoot (Join-Path $InstallRoot 'bin')
    if ($installation.registry) {
        Set-UserPath (Join-Path $InstallRoot 'bin') $true
        foreach ($subkey in @('App Paths\sesuite-webviewer.exe', 'App Paths\SESuiteWebViewer.exe', 'Uninstall\SESuiteWebViewer')) {
            $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\' + $subkey
            if (Test-Path $key) {
                $owner = if ($subkey.StartsWith('App Paths')) { (Get-Item $key).GetValue('') } else { (Get-ItemProperty $key).InstallLocation }
                if ($owner -eq $InstallRoot -or $owner -eq (Join-Path $InstallRoot 'bin\sesuite-webviewer.exe')) { Remove-Item -LiteralPath $key -Recurse -Force }
            }
        }
    }
    Remove-AppShortcuts $InstallRoot
    foreach ($name in @('current.txt', 'current.previous')) {
        $file = Join-Path $InstallRoot $name
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
    }
    # Identifica os dados preservados para permitir reinstalar na mesma pasta.
    $installation | Add-Member -NotePropertyName installed -NotePropertyValue $false -Force
    Write-Utf8 (Join-Path $InstallRoot 'installation.json') ($installation | ConvertTo-Json)
    if ($Interactive) { Show-AppMessage "Aplicativo removido. Seus dados continuam em $InstallRoot.`nAs extensoes confirmadas no navegador podem ser removidas na pagina de extensoes." }
} catch {
    if ($Interactive) { Show-AppMessage $_.Exception.Message $true }
    exit 1
} finally { if ($lock) { $lock.Dispose() } }
