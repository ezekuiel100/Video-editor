# Prepare everything the installer needs for offline AI cutout.
# Run on the BUILD machine; the installed editor needs no setup script/Python.
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$python = Join-Path $PSScriptRoot '.cutout-runtime/Scripts/python.exe'
if (-not (Test-Path -LiteralPath $python)) {
    & powershell -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'setup-cutout.ps1')
    if ($LASTEXITCODE -ne 0) { throw 'Falha ao preparar dependencias de build do recorte IA.' }
}
& $python -B (Join-Path $PSScriptRoot 'cutout/bundle.py')
if ($LASTEXITCODE -ne 0) { throw 'Falha ao montar/verificar o pacote offline de recorte IA.' }
