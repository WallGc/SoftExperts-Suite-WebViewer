$ErrorActionPreference = 'Stop'
$registryPath = 'HKCU:\Software\Microsoft\Edge\NativeMessagingHosts\com.sesuite.webviewer.session'
if (Test-Path -LiteralPath $registryPath) { Remove-Item -LiteralPath $registryPath -Force }
Write-Host 'Integracao local desregistrada. Remova tambem a extensao em edge://extensions.'
Write-Host 'Nenhum cookie do navegador ou do app foi apagado.'
