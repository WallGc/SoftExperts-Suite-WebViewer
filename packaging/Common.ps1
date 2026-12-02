$ErrorActionPreference = 'Stop'
$script:AppId = 'SESuiteWebViewer'
$script:AppName = 'SE Suite WebViewer'
$script:Utf8 = New-Object System.Text.UTF8Encoding($false)

function Write-Utf8([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, $script:Utf8)
}

function Read-Json([string]$Path) {
    Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
}

function Assert-Version([string]$Version) {
    if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "Versao invalida: $Version" }
    [void][version]$Version
}

function Assert-Repository([string]$Repository) {
    if ($Repository -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') { throw 'Repositorio GitHub invalido.' }
}

function Get-Installation([string]$Root) {
    $marker = Read-Json (Join-Path $Root 'installation.json')
    if ($marker.app_id -ne $script:AppId) { throw 'Esta pasta nao pertence ao SE Suite WebViewer.' }
    $marker
}

function Enter-InstallLock([string]$Root) {
    [IO.File]::Open((Join-Path $Root '.install.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
}

function Remove-OwnedDirectory([string]$Root, [string]$Path) {
    $base = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    $resolved = [IO.Path]::GetFullPath($Path)
    if (-not $resolved.StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) { throw 'Remocao fora da pasta autorizada.' }
    if (Test-Path -LiteralPath $resolved) {
        $item = Get-Item -LiteralPath $resolved -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Links de diretorio nao sao aceitos.' }
        # Recusa junctions tambem no interior antes de qualquer remocao recursiva.
        if (Get-ChildItem -LiteralPath $resolved -Recurse -Force | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }) {
            throw 'Link encontrado na pasta de instalacao.'
        }
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}

function Expand-CheckedPackage([string]$Package, [string]$Destination) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($Package)
    try {
        $prefix = [IO.Path]::GetFullPath($Destination).TrimEnd('\') + '\'
        $total = 0L
        foreach ($entry in $zip.Entries) {
            $name = $entry.FullName.Replace('/', '\')
            $path = [IO.Path]::GetFullPath((Join-Path $Destination $name))
            if ($name.Contains(':') -or -not $path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'Caminho invalido no pacote.' }
            $total += $entry.Length
            if ($total -gt 1GB -or $zip.Entries.Count -gt 5000) { throw 'Pacote excede o tamanho permitido.' }
        }
        [IO.Compression.ZipFileExtensions]::ExtractToDirectory($zip, $Destination)
    } finally { $zip.Dispose() }
}

function Set-UserPath([string]$Bin, [bool]$Remove = $false) {
    $old = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @($old -split ';' | Where-Object { $_ -and $_.TrimEnd('\') -ine $Bin.TrimEnd('\') })
    if (-not $Remove) { $parts += $Bin }
    [Environment]::SetEnvironmentVariable('Path', ($parts -join ';'), 'User')
}

function Register-UserApp([string]$Root, [string]$Version) {
    $exe = Join-Path $Root 'bin\sesuite-webviewer.exe'
    Set-UserPath (Join-Path $Root 'bin')
    $appKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths\sesuite-webviewer.exe'
    New-Item -Path $appKey -Force | Out-Null
    Set-Item -Path $appKey -Value $exe
    $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\SESuiteWebViewer'
    New-Item -Path $key -Force | Out-Null
    $values = @{ DisplayName = $script:AppName; DisplayVersion = $Version; Publisher = 'SE Suite WebViewer';
        InstallLocation = $Root; DisplayIcon = $exe; UninstallString = ('"{0}" --uninstall' -f $exe) }
    foreach ($name in $values.Keys) { New-ItemProperty -Path $key -Name $name -Value $values[$name] -PropertyType String -Force | Out-Null }
    New-ItemProperty -Path $key -Name NoModify -Value 1 -PropertyType DWord -Force | Out-Null
    New-ItemProperty -Path $key -Name NoRepair -Value 1 -PropertyType DWord -Force | Out-Null
}

function New-AppShortcuts([string]$Root) {
    $programs = [Environment]::GetFolderPath('Programs')
    $folder = Join-Path $programs $script:AppName
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    $shell = New-Object -ComObject WScript.Shell
    foreach ($entry in @(@('SE Suite WebViewer', ''), @('Atualizar SE Suite WebViewer', '--update'), @('Desinstalar SE Suite WebViewer', '--uninstall'))) {
        $shortcut = $shell.CreateShortcut((Join-Path $folder ($entry[0] + '.lnk')))
        $shortcut.TargetPath = Join-Path $Root 'bin\sesuite-webviewer.exe'
        $shortcut.Arguments = $entry[1]
        $shortcut.WorkingDirectory = $Root
        $shortcut.IconLocation = Join-Path $Root 'bin\sesuite-webviewer.exe'
        $shortcut.Save()
    }
}

function Remove-AppShortcuts([string]$Root) {
    $folder = Join-Path ([Environment]::GetFolderPath('Programs')) $script:AppName
    if (-not (Test-Path -LiteralPath $folder)) { return }
    $shell = New-Object -ComObject WScript.Shell
    foreach ($name in @('SE Suite WebViewer', 'Atualizar SE Suite WebViewer', 'Desinstalar SE Suite WebViewer')) {
        $path = Join-Path $folder ($name + '.lnk')
        if ((Test-Path -LiteralPath $path) -and $shell.CreateShortcut($path).TargetPath -eq (Join-Path $Root 'bin\sesuite-webviewer.exe')) {
            Remove-Item -LiteralPath $path -Force
        }
    }
    if (-not (Get-ChildItem -LiteralPath $folder -Force)) { Remove-Item -LiteralPath $folder }
}

function Install-Package([string]$Package, [string]$Root, [bool]$Registry, [string]$ExpectedVersion = '', [string]$ExpectedRepository = '') {
    $stage = Join-Path $Root ('staging-' + [guid]::NewGuid().ToString('N'))
    try {
        Expand-CheckedPackage $Package $stage
        foreach ($file in @('release.json', 'config.json', 'SE Suite WebViewer.exe', 'bin\sesuite-webviewer.exe', 'packaging\Update.ps1', 'packaging\Common.ps1', 'packaging\Uninstall.ps1')) {
            if (-not (Test-Path -LiteralPath (Join-Path $stage $file) -PathType Leaf)) { throw "Arquivo ausente: $file" }
        }
        $metadata = Read-Json (Join-Path $stage 'release.json')
        Assert-Version $metadata.version
        Assert-Repository $metadata.repository
        if ($ExpectedVersion -and $metadata.version -ne $ExpectedVersion) { throw 'Versao do pacote difere da release.' }
        if ($ExpectedRepository -and $metadata.repository -ne $ExpectedRepository) { throw 'Repositorio do pacote difere da instalacao.' }
        $versionFolder = Join-Path $Root ('versions\' + $metadata.version)
        New-Item -ItemType Directory -Path (Join-Path $Root 'versions'), (Join-Path $Root 'bin') -Force | Out-Null
        $hash = (Get-FileHash -LiteralPath $Package -Algorithm SHA256).Hash
        if (Test-Path -LiteralPath $versionFolder) {
            if (-not (Test-Path -LiteralPath (Join-Path $versionFolder '.package-sha256')) -or
                (Get-Content -LiteralPath (Join-Path $versionFolder '.package-sha256') -Raw).Trim() -ne $hash) {
                throw 'Esta versao ja existe com outro conteudo. Publique uma nova versao.'
            }
        } else {
            Write-Utf8 (Join-Path $stage '.package-sha256') $hash
            # Ambos os caminhos sao filhos da raiz de instalacao, no mesmo volume.
            $resolvedStage = [IO.Path]::GetFullPath($stage)
            $resolvedTarget = [IO.Path]::GetFullPath($versionFolder)
            $prefix = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
            if (-not $resolvedStage.StartsWith($prefix) -or -not $resolvedTarget.StartsWith($prefix)) { throw 'Destino invalido.' }
            Move-Item -LiteralPath $resolvedStage -Destination $resolvedTarget
        }
        # Nunca substitui as configuracoes, sessoes ou logs existentes.
        if (-not (Test-Path -LiteralPath (Join-Path $Root 'config.json'))) {
            Copy-Item -LiteralPath (Join-Path $versionFolder 'config.json') -Destination (Join-Path $Root 'config.json')
        }
        Copy-Item -LiteralPath (Join-Path $versionFolder 'bin\sesuite-webviewer.exe') -Destination (Join-Path $Root 'bin\sesuite-webviewer.exe') -Force
        if ($Registry) { Register-UserApp $Root $metadata.version }
        New-AppShortcuts $Root
        Write-Utf8 (Join-Path $Root 'installation.json') (@{ app_id = $script:AppId; registry = $Registry; repository = $metadata.repository; installed = $true } | ConvertTo-Json)
        # Troca atomica: as janelas abertas continuam na versao anterior.
        $current = Join-Path $Root 'current.txt'
        $next = Join-Path $Root 'current.next'
        Write-Utf8 $next $metadata.version
        if (Test-Path -LiteralPath $current) { [IO.File]::Replace($next, $current, (Join-Path $Root 'current.previous')) }
        else { [IO.File]::Move($next, $current) }
        return $metadata.version
    } finally { Remove-OwnedDirectory $Root $stage }
}

function Show-AppMessage([string]$Message, [bool]$IsError = $false) {
    Add-Type -AssemblyName System.Windows.Forms
    $icon = if ($IsError) { [Windows.Forms.MessageBoxIcon]::Error } else { [Windows.Forms.MessageBoxIcon]::Information }
    [void][Windows.Forms.MessageBox]::Show($Message, $script:AppName, [Windows.Forms.MessageBoxButtons]::OK, $icon)
}
