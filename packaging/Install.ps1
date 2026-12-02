param(
    [Parameter(Mandatory = $true)][string]$PackagePath,
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'SESuiteWebViewer\App'),
    [switch]$NoRegistry,
    [switch]$Interactive
)
. "$PSScriptRoot\Common.ps1"
$lock = $null
try {
    $InstallRoot = [IO.Path]::GetFullPath($InstallRoot)
    if (Test-Path -LiteralPath (Join-Path $InstallRoot 'installation.json')) {
        $existing = Get-Installation $InstallRoot
        if ($NoRegistry -and $existing.registry) { throw 'Use uma pasta nova para trocar para o modo sem registro.' }
        $registry = [bool]$existing.registry
    } else {
        if ((Test-Path -LiteralPath $InstallRoot) -and (Get-ChildItem -LiteralPath $InstallRoot -Force)) { throw 'Escolha uma pasta vazia para a instalacao.' }
        $registry = -not $NoRegistry
    }
    New-Item -ItemType Directory -Path $InstallRoot -Force | Out-Null
    $lock = Enter-InstallLock $InstallRoot
    $version = Install-Package $PackagePath $InstallRoot $registry
    if ($Interactive) { Show-AppMessage "Instalado: $version`nAbra SE Suite WebViewer pelo menu Iniciar.`nPara usar sesuite-webviewer no terminal, abra um terminal novo.`n`nExtensao: Opcoes > Extensao do navegador." }
} catch {
    if ($Interactive) { Show-AppMessage $_.Exception.Message $true }
    Write-Error $_
    exit 1
} finally { if ($lock) { $lock.Dispose() } }
