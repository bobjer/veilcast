#requires -Version 5.1
[CmdletBinding()]
param([switch]$SkipPackage, [switch]$Headless)
$ErrorActionPreference = 'Stop'
if (![Environment]::Is64BitProcess) { throw 'Use PowerShell x64.' }
Push-Location (Split-Path $PSScriptRoot)
try {
    foreach ($cmd in @('uv', 'cargo')) {
        if (!(Get-Command $cmd -ErrorAction SilentlyContinue)) { throw "Install $cmd first. See windows/README.md." }
    }
    $env:CARGO_TARGET_DIR = Join-Path $PWD 'target'
    cargo rustc --locked --offline --lib --release --crate-type cdylib
    if ($LASTEXITCODE -ne 0) { throw 'Rust build failed' }
    $python = '.\.venv\Scripts\python.exe'
    if (!(Test-Path $python)) {
        uv venv --python 3.11 --no-project .venv
        if ($LASTEXITCODE -ne 0) { throw 'Cannot create Python 3.11 environment' }
    }
    uv pip install --python $python -r windows\requirements.txt
    if ($LASTEXITCODE -ne 0) { throw 'Cannot install Windows adapter dependencies' }
    $check = if ($Headless) { '--check-controls' } else { '--check-ui' }
    & $python windows\veilcast.py $check
    if ($LASTEXITCODE -ne 0) { throw 'Desktop smoke test failed' }
    if ($SkipPackage) { return }
    $dest = Join-Path $PWD 'build\windows'
    New-Item -ItemType Directory -Force $dest | Out-Null
    & $python -m PyInstaller --noconfirm --onedir --console --noupx --log-level WARN --name VeilCast --distpath $dest --workpath build\pack --specpath build --add-binary "$PWD\target\release\veilcast.dll;." --collect-data mediapipe --collect-binaries mediapipe --collect-submodules pyvirtualcam --exclude-module jax --exclude-module jaxlib --exclude-module tensorflow --exclude-module IPython windows\veilcast.py
    if ($LASTEXITCODE -ne 0) { throw 'Packaging failed' }
    $app = Join-Path $dest 'VeilCast\VeilCast.exe'
    & $app $check
    if ($LASTEXITCODE -ne 0) { throw 'Packaged UI self-test failed' }
    Write-Output $app
} finally {
    Pop-Location
}
