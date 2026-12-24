# Makes this Windows computer part of a Sidelong workspace. In PowerShell:
#   $env:SIDELONG_MAC='192.168.1.20'; irm https://github.com/emr/sidelong/raw/main/agent/install.ps1 | iex
# with your Mac's address, as Sidelong shows it. Without one it looks for the Mac.
# It needs no administrator: it installs for you alone, and starts when you sign in.
# To remove it: powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Programs\sidelong-agent\uninstall.ps1"
& {
    $ErrorActionPreference = 'Stop'
    $folder = Join-Path $env:LOCALAPPDATA 'Programs\sidelong-agent'
    $run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    $arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'amd64' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    Get-Process sidelong-agent, sidelong-agentw -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$folder\*" } | Stop-Process -Force
    Start-Sleep -Milliseconds 300
    New-Item -ItemType Directory -Force $folder | Out-Null
    $ProgressPreference = 'SilentlyContinue'    # the progress bar makes downloads many times slower
    foreach ($name in 'sidelong-agent', 'sidelong-agentw') {
        $file = Join-Path $folder "$name.exe"
        if ($env:SIDELONG_AGENT) {              # a folder with ones you built yourself
            Copy-Item (Join-Path $env:SIDELONG_AGENT "$name-windows-$arch.exe") $file -Force
        } else {
            Invoke-WebRequest -UseBasicParsing "https://github.com/emr/sidelong/releases/latest/download/$name-windows-$arch.exe" -OutFile $file
        }
    }
    @"
Get-Process sidelong-agent, sidelong-agentw -ErrorAction SilentlyContinue | Where-Object { `$_.Path -like "$folder\*" } | Stop-Process -Force
Remove-ItemProperty '$run' 'Sidelong agent' -ErrorAction SilentlyContinue
Remove-Item (Join-Path `$env:APPDATA 'sidelong-agent') -Recurse -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300
Remove-Item '$folder' -Recurse -Force
"@ | Set-Content -Encoding UTF8 (Join-Path $folder 'uninstall.ps1')

    $agent = Join-Path $folder 'sidelong-agent.exe'
    if ($env:SIDELONG_MAC) { & $agent join $env:SIDELONG_MAC } else { & $agent join }
    $joined = $LASTEXITCODE -eq 0

    $background = Join-Path $folder 'sidelong-agentw.exe'
    Set-ItemProperty $run 'Sidelong agent' "`"$background`" run"
    Start-Process $background run
    # It's there already, and goes on by itself once this computer has joined.
    if (-not $joined) { Write-Host 'Open the workspace setup in Sidelong, then run this command again as it shows it.'; return }
    Write-Host 'It runs in the background from now on, and starts when you sign in.'
}
