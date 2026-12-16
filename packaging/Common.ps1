$ErrorActionPreference = 'Stop'
$script:AppId = 'SESuiteWebViewer'
$script:AppName = 'SE Suite WebViewer'
$script:AppUserModelId = 'SESuiteWebViewer.App'
$script:DefaultInstallRoot = Join-Path $env:LOCALAPPDATA 'Programs\SE Suite WebViewer'
# Local fixo usado ate a 1.5.x; instalacoes existentes continuam nele.
$script:LegacyInstallRoot = Join-Path $env:LOCALAPPDATA 'SESuiteWebViewer\App'
$script:Utf8 = New-Object System.Text.UTF8Encoding($false)

function Write-Utf8([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, $script:Utf8)
}

function Read-Json([string]$Path) {
    Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
}

function Confirm-AppUpdate([string]$Current, [string]$Version) {
    Add-Type -AssemblyName System.Windows.Forms
    $text = "A versao $Version esta disponivel (versao instalada: $Current).`n`nDeseja baixar e instalar agora?`nO aplicativo continuara aberto. Depois, feche todas as janelas e abra novamente para usar a nova versao."
    return [Windows.Forms.MessageBox]::Show($text, $script:AppName,
        [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Question,
        [Windows.Forms.MessageBoxDefaultButton]::Button2) -eq [Windows.Forms.DialogResult]::Yes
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

# Pasta sugerida: a instalacao existente (registrada ou no local antigo) ou o padrao por usuario.
function Get-ExistingInstallRoot {
    $candidates = @()
    $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\SESuiteWebViewer'
    if (Test-Path $key) { $candidates += (Get-ItemProperty $key).InstallLocation }
    $candidates += $script:LegacyInstallRoot
    foreach ($candidate in $candidates) {
        if (-not $candidate) { continue }
        try { [void](Get-Installation $candidate); return [IO.Path]::GetFullPath($candidate) } catch { }
    }
    return $null
}

function Get-DefaultInstallRoot {
    $existing = Get-ExistingInstallRoot
    if ($existing) { return $existing }
    return $script:DefaultInstallRoot
}

# Confirma que a pasta pode receber a instalacao sem administrador.
function Test-InstallRoot([string]$Root) {
    if (-not $Root -or -not [IO.Path]::IsPathRooted($Root) -or $Root.StartsWith('\\')) { throw 'Informe o caminho completo de uma pasta local, por exemplo C:\Apps\SE Suite WebViewer.' }
    $Root = [IO.Path]::GetFullPath($Root)
    if ($Root.TrimEnd('\').Length -le 3) { throw 'Escolha uma subpasta, nao a raiz da unidade.' }
    if (Test-Path -LiteralPath $Root -PathType Leaf) { throw 'O caminho escolhido e um arquivo.' }
    if ((Test-Path -LiteralPath (Join-Path $Root 'installation.json'))) { [void](Get-Installation $Root); return (Get-LongPath $Root) }
    if ((Test-Path -LiteralPath $Root) -and (Get-ChildItem -LiteralPath $Root -Force)) {
        throw "A pasta nao esta vazia:`n$Root`n`nEscolha uma pasta vazia ou uma pasta nova."
    }
    $created = -not (Test-Path -LiteralPath $Root)
    try {
        New-Item -ItemType Directory -Path $Root -Force | Out-Null
        $probe = Join-Path $Root ('.write-test-' + [guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllText($probe, 'ok')
        Remove-Item -LiteralPath $probe -Force
    } catch {
        if ($created -and (Test-Path -LiteralPath $Root)) { Remove-Item -LiteralPath $Root -Force -ErrorAction SilentlyContinue }
        throw "Sem permissao para gravar em:`n$Root`n`nA instalacao nao usa administrador. Escolha uma pasta do seu usuario (por exemplo dentro de $env:LOCALAPPDATA) ou outra pasta onde voce possa gravar."
    }
    $Root = Get-LongPath $Root
    if ($created) { Remove-Item -LiteralPath $Root -Force }
    return $Root
}

function Register-UserApp([string]$Root, [string]$Version, [bool]$AddToPath = $true) {
    $exe = Join-Path $Root 'bin\sesuite-webviewer.exe'
    Set-UserPath (Join-Path $Root 'bin') (-not $AddToPath)
    # App Paths: o Windows encontra o executavel por nome (Executar, Win+R, pesquisa).
    foreach ($name in @('sesuite-webviewer.exe', 'SESuiteWebViewer.exe')) {
        $appKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths\' + $name
        New-Item -Path $appKey -Force | Out-Null
        Set-Item -Path $appKey -Value $exe
        New-ItemProperty -Path $appKey -Name Path -Value (Join-Path $Root 'bin') -PropertyType String -Force | Out-Null
    }
    $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\SESuiteWebViewer'
    New-Item -Path $key -Force | Out-Null
    $values = @{ DisplayName = $script:AppName; DisplayVersion = $Version; Publisher = 'SE Suite WebViewer';
        InstallLocation = $Root; DisplayIcon = $exe; UninstallString = ('"{0}" --uninstall' -f $exe);
        InstallDate = (Get-Date).ToString('yyyyMMdd') }
    foreach ($name in $values.Keys) { New-ItemProperty -Path $key -Name $name -Value $values[$name] -PropertyType String -Force | Out-Null }
    New-ItemProperty -Path $key -Name NoModify -Value 1 -PropertyType DWord -Force | Out-Null
    New-ItemProperty -Path $key -Name NoRepair -Value 1 -PropertyType DWord -Force | Out-Null
    try {
        $kb = [int]((Get-ChildItem -LiteralPath (Join-Path $Root 'versions') -Recurse -File | Measure-Object Length -Sum).Sum / 1KB)
        New-ItemProperty -Path $key -Name EstimatedSize -Value $kb -PropertyType DWord -Force | Out-Null
    } catch { }
}

# Grava System.AppUserModel.ID no atalho. Com o mesmo ID adotado pelo processo do app,
# o Windows agrupa a janela com o atalho: fixar na barra de tarefas/menu Iniciar usa o
# launcher estavel (bin\sesuite-webviewer.exe), e nao o executavel interno da versao.
function Set-ShortcutAppId([string]$Shortcut, [string]$AppId) {
    if (-not ('SESuiteSetup.ShortcutId' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
namespace SESuiteSetup {
    [ComImport, Guid("00021401-0000-0000-C000-000000000046")] class CShellLink { }
    [ComImport, Guid("0000010b-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPersistFile {
        void GetClassID(out Guid id);
        [PreserveSig] int IsDirty();
        void Load([MarshalAs(UnmanagedType.LPWStr)] string file, uint mode);
        void Save([MarshalAs(UnmanagedType.LPWStr)] string file, [MarshalAs(UnmanagedType.Bool)] bool remember);
        void SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string file);
        void GetCurFile([MarshalAs(UnmanagedType.LPWStr)] out string file);
    }
    [StructLayout(LayoutKind.Sequential, Pack = 4)] struct PropertyKey { public Guid fmtid; public uint pid; }
    [StructLayout(LayoutKind.Explicit)] struct PropVariant {
        [FieldOffset(0)] public ushort vt;
        [FieldOffset(8)] public IntPtr value;
        [FieldOffset(16)] public IntPtr reserved;
    }
    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore {
        void GetCount(out uint count);
        void GetAt(uint index, out PropertyKey key);
        void GetValue(ref PropertyKey key, out PropVariant value);
        void SetValue(ref PropertyKey key, ref PropVariant value);
        void Commit();
    }
    public static class ShortcutId {
        public static void Set(string path, string appId) {
            object link = new CShellLink();
            try {
                ((IPersistFile)link).Load(path, 2);
                var key = new PropertyKey { fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"), pid = 5 };
                var value = new PropVariant { vt = 31, value = Marshal.StringToCoTaskMemUni(appId) };
                try {
                    var store = (IPropertyStore)link;
                    store.SetValue(ref key, ref value);
                    store.Commit();
                } finally { Marshal.FreeCoTaskMem(value.value); }
                ((IPersistFile)link).Save(path, true);
            } finally { Marshal.ReleaseComObject(link); }
        }
    }
}
"@
    }
    [SESuiteSetup.ShortcutId]::Set($Shortcut, $AppId)
}

function New-LauncherShortcut([string]$Path, [string]$Root, [string]$Arguments, [string]$Description, [bool]$WithAppId) {
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($Path)
    $shortcut.TargetPath = Join-Path $Root 'bin\sesuite-webviewer.exe'
    $shortcut.Arguments = $Arguments
    $shortcut.WorkingDirectory = $Root
    $shortcut.IconLocation = (Join-Path $Root 'bin\sesuite-webviewer.exe') + ',0'
    $shortcut.Description = $Description
    $shortcut.Save()
    if ($WithAppId) {
        # Sem o ID o atalho continua funcionando; apenas o agrupamento na barra de tarefas se perde.
        try { Set-ShortcutAppId $Path $script:AppUserModelId } catch { Write-Warning "AppUserModelID nao gravado: $($_.Exception.Message)" }
    }
}

function Get-ShortcutPaths {
    $programs = [Environment]::GetFolderPath('Programs')
    $tools = Join-Path $programs $script:AppName
    @{
        Main = Join-Path $programs ($script:AppName + '.lnk')
        Tools = $tools
        Update = Join-Path $tools ('Atualizar ' + $script:AppName + '.lnk')
        Uninstall = Join-Path $tools ('Desinstalar ' + $script:AppName + '.lnk')
        Legacy = Join-Path $tools ($script:AppName + '.lnk')
        Desktop = Join-Path ([Environment]::GetFolderPath('Desktop')) ($script:AppName + '.lnk')
    }
}

# Expande nomes curtos 8.3 (ex.: WALERS~1.COR); atalhos guardam o caminho longo.
function Get-LongPath([string]$Path) {
    try {
        $full = [IO.Path]::GetFullPath($Path)
        if (Test-Path -LiteralPath $full -PathType Container) {
            $long = (New-Object -ComObject Shell.Application).NameSpace($full).Self.Path
            if ($long -and [IO.Path]::IsPathRooted($long)) { return $long }
        }
        return $full
    } catch { return $Path }
}

function Test-OwnShortcut([string]$Path, [string]$Root) {
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $target = (New-Object -ComObject WScript.Shell).CreateShortcut($Path).TargetPath
    $target -ieq (Join-Path $Root 'bin\sesuite-webviewer.exe') -or $target -ieq (Join-Path (Get-LongPath $Root) 'bin\sesuite-webviewer.exe')
}

# Atalho principal direto em "Todos os aplicativos" do menu Iniciar: aparece na pesquisa
# e pode ser fixado no Iniciar ou na barra de tarefas. Ferramentas ficam numa subpasta.
function New-AppShortcuts([string]$Root, [bool]$Desktop = $false) {
    $paths = Get-ShortcutPaths
    New-Item -ItemType Directory -Path $paths.Tools -Force | Out-Null
    if (Test-OwnShortcut $paths.Legacy $Root) { Remove-Item -LiteralPath $paths.Legacy -Force }
    New-LauncherShortcut $paths.Main $Root '' 'Acessar o SE Suite em uma janela propria' $true
    New-LauncherShortcut $paths.Update $Root '--update' 'Verificar atualizacoes do SE Suite WebViewer' $false
    New-LauncherShortcut $paths.Uninstall $Root '--uninstall' 'Remover o SE Suite WebViewer' $false
    if ($Desktop) { New-LauncherShortcut $paths.Desktop $Root '' 'Acessar o SE Suite em uma janela propria' $true }
    elseif (Test-OwnShortcut $paths.Desktop $Root) { Remove-Item -LiteralPath $paths.Desktop -Force }
}

function Remove-AppShortcuts([string]$Root) {
    $paths = Get-ShortcutPaths
    foreach ($path in @($paths.Main, $paths.Update, $paths.Uninstall, $paths.Legacy, $paths.Desktop)) {
        if (Test-OwnShortcut $path $Root) { Remove-Item -LiteralPath $path -Force }
    }
    if ((Test-Path -LiteralPath $paths.Tools) -and -not (Get-ChildItem -LiteralPath $paths.Tools -Force)) { Remove-Item -LiteralPath $paths.Tools }
}

# $Options: desktop_shortcut / add_to_path. Ausente (atualizacao), mantem o que a instalacao gravou.
function Install-Package([string]$Package, [string]$Root, [bool]$Registry, [string]$ExpectedVersion = '', [string]$ExpectedRepository = '', [hashtable]$Options = $null) {
    $Options = Get-InstallOptions $Root $Registry $Options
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
        if ($Registry) { Register-UserApp $Root $metadata.version ([bool]$Options.add_to_path) }
        New-AppShortcuts $Root ([bool]$Options.desktop_shortcut)
        Write-Utf8 (Join-Path $Root 'installation.json') (@{ app_id = $script:AppId; registry = $Registry; repository = $metadata.repository; installed = $true;
            desktop_shortcut = [bool]$Options.desktop_shortcut; add_to_path = ($Registry -and [bool]$Options.add_to_path) } | ConvertTo-Json)
        # Troca atomica: as janelas abertas continuam na versao anterior.
        $current = Join-Path $Root 'current.txt'
        $next = Join-Path $Root 'current.next'
        Write-Utf8 $next $metadata.version
        if (Test-Path -LiteralPath $current) { [IO.File]::Replace($next, $current, (Join-Path $Root 'current.previous')) }
        else { [IO.File]::Move($next, $current) }
        return $metadata.version
    } finally { Remove-OwnedDirectory $Root $stage }
}

function Get-InstallOptions([string]$Root, [bool]$Registry, [hashtable]$Options) {
    $result = @{ desktop_shortcut = $false; add_to_path = $Registry }
    $marker = Join-Path $Root 'installation.json'
    if (Test-Path -LiteralPath $marker) {
        $saved = Read-Json $marker
        if ($null -ne $saved.desktop_shortcut) { $result.desktop_shortcut = [bool]$saved.desktop_shortcut }
        # Instalacoes ate a 1.5.x sempre adicionavam o PATH junto com o registro.
        if ($null -ne $saved.add_to_path) { $result.add_to_path = [bool]$saved.add_to_path }
    }
    if ($Options) { foreach ($name in @($Options.Keys)) { $result[$name] = [bool]$Options[$name] } }
    $result
}

function Show-AppMessage([string]$Message, [bool]$IsError = $false) {
    Add-Type -AssemblyName System.Windows.Forms
    $icon = if ($IsError) { [Windows.Forms.MessageBoxIcon]::Error } else { [Windows.Forms.MessageBoxIcon]::Information }
    [void][Windows.Forms.MessageBox]::Show($Message, $script:AppName, [Windows.Forms.MessageBoxButtons]::OK, $icon)
}
