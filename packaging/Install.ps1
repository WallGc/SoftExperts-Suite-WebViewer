param(
    [Parameter(Mandatory = $true)][string]$PackagePath,
    [string]$InstallRoot = '',
    [switch]$NoRegistry,
    [switch]$DesktopShortcut,
    [switch]$AddToPath,
    [switch]$NoPath,
    [switch]$Launch,
    [switch]$Interactive
)
. "$PSScriptRoot\Common.ps1"

function Get-PackageVersion([string]$Package) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($Package)
    try {
        $entry = $zip.GetEntry('release.json')
        if (-not $entry) { return '' }
        $reader = New-Object IO.StreamReader($entry.Open(), [Text.Encoding]::UTF8)
        try { return ($reader.ReadToEnd() | ConvertFrom-Json).version } finally { $reader.Dispose() }
    } catch { return '' } finally { $zip.Dispose() }
}

# Executa a instalacao propriamente dita; usada pelo assistente e pelo modo silencioso.
function Invoke-Install([string]$Root, [hashtable]$Options) {
    $Root = Test-InstallRoot $Root
    if (Test-Path -LiteralPath (Join-Path $Root 'installation.json')) {
        $existing = Get-Installation $Root
        if ($NoRegistry -and $existing.registry) { throw 'Use uma pasta nova para trocar para o modo sem registro.' }
        $registry = [bool]$existing.registry
    } else {
        $registry = -not $NoRegistry
    }
    New-Item -ItemType Directory -Path $Root -Force | Out-Null
    $lock = Enter-InstallLock $Root
    try { $version = Install-Package $PackagePath $Root $registry '' '' $Options }
    finally { $lock.Dispose() }
    return @{ Root = $Root; Version = $version }
}

function Start-InstalledApp([string]$Root) {
    Start-Process -FilePath (Join-Path $Root 'bin\sesuite-webviewer.exe') -WorkingDirectory $Root
}

# Assistente grafico: pergunta a pasta e as opcoes, instala e mostra onde ficaram os arquivos.
function Show-InstallWizard([string]$SuggestedRoot) {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    $version = Get-PackageVersion $PackagePath
    $existingRoot = Get-ExistingInstallRoot
    # Só trava a pasta quando a sugestão é a própria instalação existente.
    if ($existingRoot -and $SuggestedRoot -ine $existingRoot) { $existingRoot = $null }
    $saved = if ($existingRoot) { Get-InstallOptions $existingRoot ([bool](Get-Installation $existingRoot).registry) $null } else { @{ desktop_shortcut = $false; add_to_path = $false } }
    $script:wizardResult = $null

    $form = New-Object Windows.Forms.Form
    $form.Text = "Instalar $($script:AppName)"
    $form.ClientSize = New-Object Drawing.Size(560, 360)
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.StartPosition = 'CenterScreen'
    $form.Font = New-Object Drawing.Font('Segoe UI', 9)
    # O Setup.exe (OCRAN) repassa seu caminho; o icone dele e o icone do aplicativo.
    if ($env:OCRAN_EXECUTABLE -and (Test-Path -LiteralPath $env:OCRAN_EXECUTABLE)) {
        try { $form.Icon = [Drawing.Icon]::ExtractAssociatedIcon($env:OCRAN_EXECUTABLE) } catch { }
    }

    $title = New-Object Windows.Forms.Label
    $title.Text = if ($version) { "$($script:AppName) $version" } else { $script:AppName }
    $title.Font = New-Object Drawing.Font('Segoe UI', 14, [Drawing.FontStyle]::Bold)
    $title.SetBounds(20, 16, 520, 30)
    $form.Controls.Add($title)

    $intro = New-Object Windows.Forms.Label
    $intro.Text = if ($existingRoot) {
        'Uma instalação existente foi encontrada e será atualizada. Configurações, sessão e logs são preservados.'
    } else {
        'Escolha onde instalar. Não é necessário ser administrador: use uma pasta em que você possa gravar.'
    }
    $intro.SetBounds(20, 52, 520, 36)
    $form.Controls.Add($intro)

    $folderLabel = New-Object Windows.Forms.Label
    $folderLabel.Text = 'Pasta de instalação:'
    $folderLabel.SetBounds(20, 96, 520, 18)
    $form.Controls.Add($folderLabel)

    $folder = New-Object Windows.Forms.TextBox
    $folder.Text = $SuggestedRoot
    $folder.SetBounds(20, 116, 420, 24)
    $form.Controls.Add($folder)

    $browse = New-Object Windows.Forms.Button
    $browse.Text = 'Procurar...'
    $browse.SetBounds(448, 114, 92, 27)
    $form.Controls.Add($browse)
    if ($existingRoot) { $folder.ReadOnly = $true; $browse.Enabled = $false }

    $browse.Add_Click({
        $dialog = New-Object Windows.Forms.FolderBrowserDialog
        $dialog.Description = 'Escolha a pasta onde o SE Suite WebViewer será instalado. Uma subpasta "SE Suite WebViewer" será criada se a pasta escolhida já tiver arquivos.'
        $dialog.ShowNewFolderButton = $true
        $current = $folder.Text
        while ($current -and -not (Test-Path -LiteralPath $current)) { $current = Split-Path $current -Parent }
        if ($current) { $dialog.SelectedPath = $current }
        if ($dialog.ShowDialog($form) -eq 'OK') {
            $chosen = $dialog.SelectedPath
            $isInstall = Test-Path -LiteralPath (Join-Path $chosen 'installation.json')
            $isEmpty = -not (Get-ChildItem -LiteralPath $chosen -Force -ErrorAction SilentlyContinue)
            $folder.Text = if ($isInstall -or ($isEmpty -and (Split-Path $chosen -Leaf) -ieq $script:AppName)) { $chosen } else { Join-Path $chosen $script:AppName }
        }
    })

    $startMenu = New-Object Windows.Forms.Label
    $startMenu.Text = 'O atalho será criado no menu Iniciar: pesquise "SE Suite" e use "Fixar no Início" ou "Fixar na barra de tarefas".'
    $startMenu.SetBounds(20, 152, 520, 34)
    $form.Controls.Add($startMenu)

    $desktop = New-Object Windows.Forms.CheckBox
    $desktop.Text = 'Criar atalho na área de trabalho'
    $desktop.Checked = [bool]$saved.desktop_shortcut
    $desktop.SetBounds(20, 192, 520, 22)
    $form.Controls.Add($desktop)

    $path = New-Object Windows.Forms.CheckBox
    $path.Text = 'Disponibilizar o comando "sesuite-webviewer" no terminal (opcional)'
    $path.Checked = [bool]$saved.add_to_path
    $path.Enabled = -not $NoRegistry
    $path.SetBounds(20, 216, 520, 22)
    $form.Controls.Add($path)

    $launch = New-Object Windows.Forms.CheckBox
    $launch.Text = 'Abrir o SE Suite WebViewer ao concluir'
    $launch.Checked = $true
    $launch.SetBounds(20, 240, 520, 22)
    $form.Controls.Add($launch)

    $status = New-Object Windows.Forms.Label
    $status.SetBounds(20, 272, 520, 36)
    $form.Controls.Add($status)

    $openFolder = New-Object Windows.Forms.Button
    $openFolder.Text = 'Abrir pasta'
    $openFolder.SetBounds(256, 318, 92, 28)
    $openFolder.Visible = $false
    $form.Controls.Add($openFolder)

    $install = New-Object Windows.Forms.Button
    $install.Text = if ($existingRoot) { 'Atualizar' } else { 'Instalar' }
    $install.SetBounds(356, 318, 88, 28)
    $form.Controls.Add($install)
    $form.AcceptButton = $install

    $cancel = New-Object Windows.Forms.Button
    $cancel.Text = 'Cancelar'
    $cancel.SetBounds(452, 318, 88, 28)
    $cancel.DialogResult = 'Cancel'
    $form.Controls.Add($cancel)
    $form.CancelButton = $cancel

    $openFolder.Add_Click({ Start-Process -FilePath (Join-Path $env:WINDIR 'explorer.exe') -ArgumentList ('"' + $script:wizardResult.Root + '"') })

    $install.Add_Click({
        if ($script:wizardResult) { $form.DialogResult = 'OK'; $form.Close(); return }
        foreach ($control in @($folder, $browse, $desktop, $path, $launch, $install, $cancel)) { $control.Enabled = $false }
        $status.ForeColor = [Drawing.SystemColors]::ControlText
        $status.Text = 'Instalando, aguarde...'
        $form.Cursor = 'WaitCursor'
        [Windows.Forms.Application]::DoEvents()
        try {
            $result = Invoke-Install $folder.Text.Trim() @{ desktop_shortcut = $desktop.Checked; add_to_path = $path.Checked }
            $result.Launch = $launch.Checked
            $script:wizardResult = $result
            $title.Text = "$($script:AppName) $($result.Version) instalado"
            $intro.Text = 'Abra pelo menu Iniciar (pesquise "SE Suite"). Para fixar, clique com o botão direito no atalho e escolha "Fixar na barra de tarefas" ou "Fixar no Início".'
            $folderLabel.Text = 'Arquivos instalados em:'
            $folder.Text = $result.Root
            $folder.ReadOnly = $true
            $folder.Enabled = $true
            $startMenu.Text = 'Atalho criado no menu Iniciar' + $(if ($desktop.Checked) { ' e na área de trabalho.' } else { '.' })
            foreach ($control in @($desktop, $path, $launch, $browse)) { $control.Visible = $false }
            $status.Top = 196
            $status.Text = 'Para remover depois: Configurações > Aplicativos > Aplicativos instalados, ou "Desinstalar SE Suite WebViewer" no menu Iniciar.'
            $install.Text = 'Concluir'
            $install.Enabled = $true
            $openFolder.Visible = $true
            $cancel.Visible = $false
        } catch {
            $status.ForeColor = [Drawing.Color]::Firebrick
            $status.Text = $_.Exception.Message.Split("`n")[0]
            foreach ($control in @($desktop, $launch, $install, $cancel)) { $control.Enabled = $true }
            $path.Enabled = -not $NoRegistry
            if (-not $existingRoot) { $folder.Enabled = $true; $browse.Enabled = $true }
            else { $folder.Enabled = $true }
            [void][Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, $script:AppName, 'OK', 'Error')
        } finally { $form.Cursor = 'Default' }
    })

    [void]$form.ShowDialog()
    $form.Dispose()
    return $script:wizardResult
}

try {
    if ($Interactive) {
        $suggested = if ($InstallRoot) { [IO.Path]::GetFullPath($InstallRoot) } else { Get-DefaultInstallRoot }
        $result = Show-InstallWizard $suggested
        if (-not $result) { exit 0 }  # cancelado pelo usuario
        if ($result.Launch) { Start-InstalledApp $result.Root }
    } else {
        $root = if ($InstallRoot) { $InstallRoot } else { Get-DefaultInstallRoot }
        # Opcoes nao informadas mantem o que a instalacao existente gravou.
        $options = @{}
        if ($PSBoundParameters.ContainsKey('DesktopShortcut')) { $options.desktop_shortcut = [bool]$DesktopShortcut }
        if ($AddToPath) { $options.add_to_path = $true }
        if ($NoPath) { $options.add_to_path = $false }
        $result = Invoke-Install $root $options
        Write-Output "Instalado: $($result.Version) em $($result.Root)"
        if ($Launch) { Start-InstalledApp $result.Root }
    }
} catch {
    if ($Interactive) { Show-AppMessage $_.Exception.Message $true }
    Write-Error $_
    exit 1
}
