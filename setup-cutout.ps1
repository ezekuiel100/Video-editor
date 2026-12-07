$ErrorActionPreference = 'Stop'
$runtime = Join-Path $PSScriptRoot '.cutout-runtime'
python -m venv --system-site-packages $runtime
if ($LASTEXITCODE -ne 0) { throw 'Python 3.10+ e necessario para preparar o recorte IA.' }
& "$runtime/Scripts/python.exe" -m pip install -r "$PSScriptRoot/cutout/requirements.txt"
if ($LASTEXITCODE -ne 0) { throw 'Falha ao instalar o motor de recorte IA.' }
& "$runtime/Scripts/python.exe" -c 'from transformers import Sam2VideoModel, Sam2VideoProcessor; print("Recorte IA pronto")'
if ($LASTEXITCODE -ne 0) { throw 'Falha ao verificar o motor de recorte IA.' }
