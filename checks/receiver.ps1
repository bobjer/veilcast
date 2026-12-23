$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$profileDir = Join-Path $env:TEMP ('VeilCastTest-'+[guid]::NewGuid())
$url='http://127.0.0.1:18964/'
$chrome = "$env:ProgramFiles\Google\Chrome\Application\chrome.exe"
$p=Start-Process $chrome -ArgumentList @('--headless=new','--no-first-run','--no-default-browser-check','--disable-background-networking','--autoplay-policy=no-user-gesture-required','--disable-renderer-backgrounding','--disable-background-timer-throttling',("--user-data-dir=" + $profileDir),($url+'#receiver')) -PassThru
try {
    $end = (Get-Date).AddSeconds(110)
    while ((Get-Date) -lt $end -and !$p.HasExited) {
        Start-Sleep -Seconds 2
        if ((Invoke-RestMethod ($url+'done') -TimeoutSec 5) -eq 'yes') { break }
    }
} finally {
    if (!$p.HasExited) { Stop-Process -InputObject $p }
    Start-Sleep -Milliseconds 350
    if (Test-Path $profileDir) { Remove-Item -LiteralPath $profileDir -Recurse -Force -ErrorAction SilentlyContinue }
}
