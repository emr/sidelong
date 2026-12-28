# Makes this Windows computer part of a Sidelong workspace. In PowerShell:
#   $env:SIDELONG_MAC='192.168.1.20'; irm https://github.com/emr/sidelong/raw/main/agent/install.ps1 | iex
# with your Mac's address, as Sidelong shows it. Without one it looks for the Mac.
# It installs for you alone and needs no administrator, unless the Mac's firewall lets nothing in (see below). If this PC has several
# accounts, it offers to install for all of them, which does. It starts when you sign in.
# To remove it: powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Programs\sidelong-agent\uninstall.ps1"
# or, if it's there for all accounts: powershell -ExecutionPolicy Bypass -File "$env:ProgramFiles\Sidelong agent\uninstall.ps1"
& {
    $ErrorActionPreference = 'Stop'
    $own = Join-Path $env:LOCALAPPDATA 'Programs\sidelong-agent'
    $shared = Join-Path $(if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }) 'Sidelong agent'
    $data = Join-Path $env:ProgramData 'sidelong-agent'     # its settings, when it's there for all accounts
    $run = 'Software\Microsoft\Windows\CurrentVersion\Run'
    $arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'amd64' }
    $names = 'sidelong-agent', 'sidelong-agentw'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    function Quote($text) { "'" + [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($text) + "'" }

    # Runs a script as administrator, for which Windows asks.
    function Invoke-Elevated($script) {
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes("`$ErrorActionPreference = 'Stop'`ntrap { exit 1 }`n$script"))
        $process = Start-Process powershell -Verb RunAs -Wait -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-EncodedCommand', $encoded
        if ($process.ExitCode) { throw 'The administrator''s part failed.' }
    }

    # Lets the Mac connect to the agent in this folder, from your own network only.
    function Get-FirewallScript($folder) {
        "Remove-NetFirewallRule -Name 'sidelong-agent*' -ErrorAction SilentlyContinue"
        foreach ($name in $names) {
            $file = Quote (Join-Path $folder "$name.exe")
            # One that Windows made when somebody said no would win.
            "Get-NetFirewallApplicationFilter -Program $file -ErrorAction SilentlyContinue | Remove-NetFirewallRule"
            "New-NetFirewallRule -Name '$name' -DisplayName 'Sidelong agent' -Direction Inbound -Action Allow -Protocol TCP -LocalPort 24812 -RemoteAddress LocalSubnet -Program $file | Out-Null"
        }
    }
    function Test-Firewall { @(Get-NetFirewallRule -Name $names -ErrorAction SilentlyContinue).Count -eq 2 }

    # Only the account on the screen sees the keyboards, mice and monitors, so each one needs an agent.
    $profiles = @(Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' |
        Where-Object { $_.PSChildName -match '^S-1-(5-21|12-1)-' } | ForEach-Object { $_.GetValue('ProfileImagePath') } |
        Where-Object { $_ -and (Test-Path -LiteralPath $_) })
    $isForAll = Test-Path (Join-Path $shared 'sidelong-agentw.exe')
    if (-not $isForAll -and $profiles.Count -gt 1) {
        $answer = Read-Host "This PC has $($profiles.Count) accounts. Install Sidelong's agent for all of them? Windows asks for an administrator. [Y/n]"
        $isForAll = $answer.Trim() -in '', 'y', 'yes'
    }
    $folder = if ($isForAll) { $shared } else { $own }

    $new = Join-Path $env:TEMP "sidelong-agent-$PID"
    New-Item -ItemType Directory -Force $new | Out-Null
    $ProgressPreference = 'SilentlyContinue'    # the progress bar makes downloads many times slower
    foreach ($name in $names) {
        $file = Join-Path $new "$name.exe"
        if ($env:SIDELONG_AGENT) {              # a folder with ones you built yourself
            Copy-Item (Join-Path $env:SIDELONG_AGENT "$name-windows-$arch.exe") $file -Force
        } else {
            Invoke-WebRequest -UseBasicParsing "https://github.com/emr/sidelong/releases/latest/download/$name-windows-$arch.exe" -OutFile $file
        }
    }

    if ($isForAll) {
        # This account's comes first.
        $homes = (@($env:USERPROFILE) + @($profiles | Where-Object { $_ -ne $env:USERPROFILE }) | ForEach-Object { Quote $_ }) -join ', '
        # Nobody but administrators can get at the settings' folder before it's ready, and none is used that somebody else made. In
        # other accounts' folders this only reads, because they could lead anywhere. Their own agents quit by themselves.
        $script = @"
`$names = 'sidelong-agent', 'sidelong-agentw'
`$shared, `$data, `$new = $(Quote $shared), $(Quote $data), $(Quote $new)
Get-Process `$names -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep 1
if (-not (Test-Path "`$shared\sidelong-agentw.exe")) {
    `$made = "`$data-`$([guid]::NewGuid())"
    `$rights = New-Object Security.AccessControl.DirectorySecurity
    `$rights.SetSecurityDescriptorSddlForm('D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)')
    [IO.Directory]::CreateDirectory(`$made, `$rights) | Out-Null
    # If one account's agent is paired with a Mac, this PC stays so.
    foreach (`$folder in $homes) {
        try { `$text = [IO.File]::ReadAllText("`$folder\AppData\Roaming\sidelong-agent\agent.json"); `$mac = (ConvertFrom-Json `$text).mac } catch { continue }
        if (`$mac) { [IO.File]::WriteAllText("`$made\agent.json", `$text); break }
    }
    # All accounts keep their settings there. They're one computer to your Mac.
    `$rights.SetSecurityDescriptorSddlForm('D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1301bf;;;BU)')
    [IO.Directory]::SetAccessControl(`$made, `$rights)
    if (Test-Path `$data) { cmd /c rd /s /q `$data }
    Rename-Item `$made (Split-Path -Leaf `$data)
}
New-Item -ItemType Directory -Force `$shared | Out-Null
foreach (`$name in `$names) { Copy-Item "`$new\`$name.exe" `$shared -Force }
Set-ItemProperty 'HKLM:\$run' 'Sidelong agent' "``"`$shared\sidelong-agentw.exe``" run"
if (Get-NetFirewallRule -Name 'sidelong-agent*' -ErrorAction SilentlyContinue) {
$((Get-FirewallScript $shared) -join "`n")
}
@'
if (([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(544)) {
    Get-Process sidelong-agent, sidelong-agentw -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep 1
    Remove-NetFirewallRule -Name 'sidelong-agent*' -ErrorAction SilentlyContinue
    Remove-ItemProperty 'HKLM:\$run' 'Sidelong agent' -ErrorAction SilentlyContinue
    cmd /c rd /s /q "`$env:ProgramData\sidelong-agent"
    Remove-Item `$PSScriptRoot -Recurse -Force
} else {
    Start-Process powershell -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "``"`$PSCommandPath``""
    # Its log. The other accounts keep theirs.
    if (-not (Test-Path `$PSScriptRoot)) { Remove-Item (Join-Path `$env:APPDATA 'sidelong-agent') -Recurse -Force -ErrorAction SilentlyContinue }
}
'@ | Set-Content -Encoding UTF8 "`$shared\uninstall.ps1"
"@
        Write-Host 'Windows asks you for an administrator, to install it for all accounts.'
        Invoke-Elevated $script
        # The one that was there for this account alone.
        Remove-ItemProperty "HKCU:\$run" 'Sidelong agent' -ErrorAction SilentlyContinue
        Remove-Item $own, (Join-Path $env:APPDATA 'sidelong-agent\agent.json') -Recurse -Force -ErrorAction SilentlyContinue
    } else {
        Get-Process $names -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$own\*" } | Stop-Process -Force
        Start-Sleep -Milliseconds 300
        New-Item -ItemType Directory -Force $own | Out-Null
        foreach ($name in $names) { Copy-Item (Join-Path $new "$name.exe") $own -Force }
        @"
if (Get-NetFirewallRule -Name 'sidelong-agent*' -ErrorAction SilentlyContinue) {
    try { Start-Process powershell -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', "Remove-NetFirewallRule -Name 'sidelong-agent*'" } catch {}
}
Get-Process sidelong-agent, sidelong-agentw -ErrorAction SilentlyContinue | Where-Object { `$_.Path -like "$own\*" } | Stop-Process -Force
Start-Sleep -Milliseconds 300
Remove-ItemProperty 'HKCU:\$run' 'Sidelong agent' -ErrorAction SilentlyContinue
Remove-Item (Join-Path `$env:APPDATA 'sidelong-agent') -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item '$own' -Recurse -Force
"@ | Set-Content -Encoding UTF8 (Join-Path $own 'uninstall.ps1')
    }
    Remove-Item $new -Recurse -Force

    $agent = Join-Path $folder 'sidelong-agent.exe'
    if ($env:SIDELONG_MAC) { & $agent join $env:SIDELONG_MAC } else { & $agent join }
    if ($LASTEXITCODE -eq 3) {
        # The Mac's firewall lets nothing in, so the Mac connects to this computer. Its own firewall has to let it.
        $isOpen = Test-Firewall
        if (-not $isOpen) {
            Write-Host 'Windows asks you to let the agent accept connections from your own network.'
            try { Invoke-Elevated ((Get-FirewallScript $folder) -join "`n"); $isOpen = $true } catch { Write-Host "Without that, Sidelong can't connect to this computer." }
        }
        if ($isOpen) { & $agent join --wait }
    }
    $joined = $LASTEXITCODE -eq 0

    $background = Join-Path $folder 'sidelong-agentw.exe'
    if (-not $isForAll) { Set-ItemProperty "HKCU:\$run" 'Sidelong agent' "`"$background`" run" }
    Start-Process $background run
    # It's there already, and goes on by itself once this computer has joined.
    if (-not $joined) { Write-Host 'Open the workspace setup in Sidelong, then run this command again as it shows it.'; return }
    Write-Host 'It runs in the background from now on, and starts when you sign in.'
    if ($isForAll) { Write-Host 'In accounts that are signed in now, it starts the next time they sign in.' }
}
