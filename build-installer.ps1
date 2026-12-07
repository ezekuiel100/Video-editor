# build-installer.ps1 - recompila o editor em release e gera o instalador.
# Uso:  powershell -ExecutionPolicy Bypass -File build-installer.ps1
# Saida: dist\Output\EditorDeVideo-Setup.exe
# NOTA: manter este arquivo 100% ASCII! O PowerShell 5.1 le .ps1 sem BOM como ANSI e o
# travessao U+2014 vira uma aspa curva (byte 0x94) que FECHA strings no meio (erro de parse).
#
# Pre-requisitos (uma vez):
#   - Odin no PATH
#   - Inno Setup 6.3+  (winget install JRSoftware.InnoSetup)
#   - dist\ffmpeg.exe e dist\ffprobe.exe presentes (build GPL win64 com nvenc/nvdec/x264/vorbis)

$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

Write-Host "[1/5] Compilando o recurso do icone (icon.rc -> icon.res)..." -ForegroundColor Cyan
$rc = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\rc.exe" -ErrorAction SilentlyContinue |
      Sort-Object FullName | Select-Object -Last 1
if (-not $rc) { throw "rc.exe (Windows SDK) nao encontrado." }
& $rc.FullName /nologo /fo icon.res icon.rc
if ($LASTEXITCODE -ne 0) { throw "Falha ao compilar icon.rc." }

Write-Host "[2/5] Compilando editor.exe (release, sem console, com icone)..." -ForegroundColor Cyan
odin build src -out:editor.exe -subsystem:windows -o:speed -extra-linker-flags:"icon.res"
if ($LASTEXITCODE -ne 0) { throw "Falha ao compilar o editor." }

# ffmpeg empacotado precisa existir
foreach ($f in @("dist\ffmpeg.exe", "dist\ffprobe.exe")) {
    if (-not (Test-Path $f)) { throw "Faltando $f - copie um build GPL win64 do ffmpeg para dist\." }
}

# DLLs da libav (decoder persistente do scrub). Opcional: sem elas o editor cai no ffmpeg por processo.
$lavDlls = @("avutil-61.dll", "swscale-10.dll", "swresample-7.dll", "avcodec-63.dll", "avformat-63.dll")
foreach ($d in $lavDlls) {
    $src = "third_party\ffmpeg\bin\$d"
    if (Test-Path $src) { Copy-Item $src "dist\$d" -Force }
    else { Write-Host "Aviso: $src ausente - scrub sem decoder persistente." -ForegroundColor Yellow }
}

# Whisper (small / Maximo): se faltar, baixa agora para a 1a transcricao ja sair pronta
$sttOk = (Test-Path "stt\whisper-cli.exe") -and (Test-Path "stt\ggml-small.bin")
if (-not $sttOk) {
    Write-Host "Whisper nao esta em stt\ - baixando motor + modelos (fetch-stt.ps1)..." -ForegroundColor Cyan
    & powershell -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "fetch-stt.ps1")
    if ($LASTEXITCODE -ne 0) { throw "Falha ao baixar o Whisper. Rode fetch-stt.ps1 e tente de novo." }
}

Write-Host "[3/5] Preparando Python + IA + ambos os modelos para uso offline..." -ForegroundColor Cyan
& powershell -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "fetch-cutout.ps1")
if ($LASTEXITCODE -ne 0) { throw "Falha ao preparar o recorte IA offline." }

Write-Host "[4/5] Localizando o Inno Setup (ISCC.exe)..." -ForegroundColor Cyan
# The CUDA/PyTorch wheels also need Microsoft's C++ runtime on clean Windows.
$vcRedist = Join-Path $PSScriptRoot 'dist/VC_redist.x64.exe'
if (-not (Test-Path -LiteralPath $vcRedist)) {
    & curl.exe -sS -L --fail --retry 3 --max-time 120 -o "$vcRedist.partial" 'https://aka.ms/vc14/vc_redist.x64.exe'
    if ($LASTEXITCODE -ne 0) { throw 'Falha ao baixar Visual C++ Redistributable.' }
    Move-Item -LiteralPath "$vcRedist.partial" -Destination $vcRedist -Force
}
$iscc = @(
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
    "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { throw "ISCC.exe nao encontrado. Instale: winget install JRSoftware.InnoSetup" }

Write-Host "[5/5] Compilando o instalador..." -ForegroundColor Cyan
& $iscc setup.iss
if ($LASTEXITCODE -ne 0) { throw "Falha ao compilar o instalador." }

Write-Host "`nPronto: dist\Output\EditorDeVideo-Setup.exe" -ForegroundColor Green
