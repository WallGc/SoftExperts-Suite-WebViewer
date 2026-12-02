# Baixa o WebView2Loader.dll oficial da Microsoft (pacote NuGet Microsoft.Web.WebView2).
# É a única DLL de que o app precisa — o motor (Edge WebView2 Runtime) já vem no Windows.
# Rodar uma vez:  powershell -ExecutionPolicy Bypass -File .\baixar-dlls.ps1

$ErrorActionPreference = "Stop"
$version = "1.0.4370.26"
$vendor = Join-Path (Split-Path $PSScriptRoot -Parent) "vendor"
New-Item -ItemType Directory -Force $vendor | Out-Null

$tmp = Join-Path $env:TEMP "webview2-nuget-$version.zip"
Write-Host "Baixando Microsoft.Web.WebView2 $version (NuGet) ..."
Invoke-WebRequest "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/$version/microsoft.web.webview2.$version.nupkg" -OutFile $tmp

Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead($tmp)
try {
    $entry = $zip.Entries | Where-Object { $_.FullName -eq "build/native/x64/WebView2Loader.dll" }
    [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $vendor "WebView2Loader.dll"), $true)
} finally {
    $zip.Dispose()
    Remove-Item $tmp -ErrorAction SilentlyContinue
}

$dll = Get-Item (Join-Path $vendor "WebView2Loader.dll")
$sig = Get-AuthenticodeSignature $dll.FullName
"{0} bytes  {1}  assinatura: {2} ({3})" -f $dll.Length, $dll.Name, $sig.Status, $sig.SignerCertificate.Subject
