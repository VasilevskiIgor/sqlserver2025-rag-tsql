# Starts the demo environment (no administrator rights needed), e.g. after a reboot.
# Ollama usually starts with Windows; the Caddy HTTPS proxy for SQL Server has to be started.
# Stop the proxy: Stop-Process -Name caddy

$caddyfile = Join-Path $PSScriptRoot 'Caddyfile'

# Find caddy.exe: PATH first, then the winget package folder
$caddy = (Get-Command caddy -ErrorAction SilentlyContinue).Source
if (-not $caddy) {
    $caddy = Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter caddy.exe -ErrorAction SilentlyContinue |
             Select-Object -First 1 -ExpandProperty FullName
}

if (-not (Get-Process ollama -ErrorAction SilentlyContinue)) {
    Write-Host 'Ollama is not running: start it from the Start menu.' -ForegroundColor Yellow
}

if (Get-NetTCPConnection -State Listen -LocalPort 11435 -ErrorAction SilentlyContinue) {
    Write-Host 'Something already listens on https://localhost:11435 (proxy running).'
} elseif (-not $caddy) {
    Write-Host 'caddy.exe not found. Install it: winget install CaddyServer.Caddy (README, step 2).' -ForegroundColor Red
    return
} else {
    Start-Process -FilePath $caddy -ArgumentList 'run', '--config', "`"$caddyfile`"" `
        -WorkingDirectory $PSScriptRoot -WindowStyle Hidden `
        -RedirectStandardError "$env:TEMP\caddy-ragdemo.log" -RedirectStandardOutput "$env:TEMP\caddy-ragdemo.out.log"
    Start-Sleep -Seconds 3
    Write-Host "Caddy started (log: $env:TEMP\caddy-ragdemo.log)."
}

# End-to-end check: HTTPS → Caddy → Ollama → bge-m3
try {
    $body = '{"model":"bge-m3","input":"test"}'
    $dims = (Invoke-RestMethod -Uri https://localhost:11435/api/embed -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 60).embeddings[0].Count
    Write-Host "OK: https://localhost:11435 -> Ollama, embedding with $dims dimensions" -ForegroundColor Green
} catch {
    Write-Host "HTTPS test failed: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'Check: is the Caddy certificate trusted (README, step 2.3)? Is bge-m3 pulled (ollama list)?'
}
