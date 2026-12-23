#requires -Version 5.1
[CmdletBinding()]
param([switch]$Install, [switch]$CheckOnly)
$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell.' }
if ($Install -and $CheckOnly) { throw 'Use either -Install or -CheckOnly.' }

function Test-ObsCamera {
    $key = 'HKLM:\SOFTWARE\Classes\CLSID\{860BB310-5D01-11d0-BD3B-00A0C911CE86}\Instance'
    foreach ($device in (Get-ChildItem -LiteralPath $key -ErrorAction SilentlyContinue)) {
        $info = Get-ItemProperty -LiteralPath $device.PSPath
        if ($info.FriendlyName -eq 'OBS Virtual Camera') {
            $cls = "HKLM:\SOFTWARE\Classes\CLSID\$($info.CLSID)\InprocServer32"
            if ((Test-Path $cls) -and (Test-Path -LiteralPath (Get-Item $cls).GetValue(''))) { return $true }
        }
    }
    return $false
}

if (Test-ObsCamera) { Write-Output 'OBS Virtual Camera registered (x64).'; return }
if ($CheckOnly) { throw 'OBS Virtual Camera missing. Run setup-virtual-camera.ps1 as administrator.' }
$admin = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (!$admin.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run setup in elevated PowerShell.' }
$obs = Join-Path $env:ProgramFiles 'obs-studio'
$register = Join-Path $obs 'data\obs-plugins\win-dshow\virtualcam-install.bat'
if (!(Test-Path $register)) {
    if (!$Install) { throw 'Install OBS Studio first, or specify -Install.' }
    if (Test-Path "$obs\bin\64bit\obs64.exe") { throw 'OBS already installed without the camera files. Repair OBS first.' }
    $url = 'https://github.com/obsproject/obs-studio/releases/download/33.0.3/OBS-Studio-33.0.3-Windows-x64-Installer.exe'
    $sha = '700be33c01468c2a1e43820bbcc49ba914f570f0f82250022bb680fba43b2a67'
    $installer = Join-Path $env:TEMP ("VeilCast-OBS-" + [guid]::NewGuid() + '.exe')
    try {
        curl.exe -fLsS --retry 1 --max-time 420 -o $installer $url
        if ($LASTEXITCODE -ne 0 -or (Get-FileHash $installer).Hash -ne $sha) { throw 'OBS download or SHA-256 mismatch.' }
        if ((Get-AuthenticodeSignature $installer).Status -ne 'Valid') { throw 'Invalid OBS signature.' }
        $p = Start-Process -FilePath $installer -ArgumentList '/S' -PassThru -Wait
        if ($p.ExitCode -ne 0) { throw "OBS installer exit code $($p.ExitCode)." }
    } finally {
        if (Test-Path $installer) { Remove-Item -LiteralPath $installer }
    }
}
if (!(Test-ObsCamera)) {
    if (!(Test-Path $register)) { throw 'OBS camera registration script not found.' }
    Push-Location (Split-Path $register)
    try { '' | & $register } finally { Pop-Location }
}
if (!(Test-ObsCamera)) { throw 'OBS Virtual Camera is not registered in 64-bit DirectShow.' }
Write-Output 'OBS Virtual Camera registered (x64).'
