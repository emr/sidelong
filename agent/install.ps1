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
        Write-Host "This PC has $($profiles.Count) accounts. Windows shows the keyboards, mice and monitors only to the one that's on the screen, so each needs the agent."
        Write-Host 'If you install it for all of them, your Mac shows what the AI sessions of the account on the screen are about, and every account of this PC can change which Mac that is.'
        $answer = Read-Host 'Install it for all accounts? Windows asks for an administrator. [Y/n]'
        $isForAll = $answer.Trim() -in '', 'y', 'yes'
    }
    $folder = if ($isForAll) { $shared } else { $own }

    $new = Join-Path $env:TEMP "sidelong-agent-$PID"
    try {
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
            # If this account's agent is paired with a Mac, the PC stays so.
            $settings = Join-Path $env:APPDATA 'sidelong-agent\agent.json'
            if (Test-Path $settings) { Copy-Item $settings $new }
            # An administrator never does anything by a path that another account can bend. So the settings' folder is made
            # anew, and only administrators can get at it before it's ready. Then the accounts can change the files in it, but not
            # the folder: they can't remove it, make folders in it, or put a link in its place, because for them it's never empty.
            # The agents that other accounts had for themselves retire by themselves.
            $script = @"
`$names = 'sidelong-agent', 'sidelong-agentw'
`$shared, `$data, `$new = $(Quote $shared), $(Quote $data), $(Quote $new)
Get-Process `$names -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep 1
if (-not (Test-Path "`$shared\sidelong-agentw.exe") -or -not (Test-Path `$data)) {
    `$made = "`$data-`$([guid]::NewGuid())"
    `$rights = New-Object Security.AccessControl.DirectorySecurity
    `$rights.SetSecurityDescriptorSddlForm('D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)', 'Access')
    [IO.Directory]::CreateDirectory(`$made, `$rights) | Out-Null
    if (Test-Path "`$new\agent.json") { Copy-Item "`$new\agent.json" `$made }
    [IO.File]::WriteAllText("`$made\keep", 'This file keeps the folder in its place. The uninstaller of Sidelong''s agent removes both.')
    `$kept = New-Object Security.AccessControl.FileSecurity
    `$kept.SetSecurityDescriptorSddlForm('D:P(A;;FA;;;SY)(A;;FA;;;BA)', 'Access')
    [IO.File]::SetAccessControl("`$made\keep", `$kept)
    `$rights.SetSecurityDescriptorSddlForm('D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OIIO;0x1301bf;;;BU)(A;;0x1200ab;;;BU)', 'Access')
    [IO.Directory]::SetAccessControl(`$made, `$rights)
    # One that's in the way goes aside in one step, and stays if there's something in it.
    try { [IO.Directory]::Move(`$data, "`$made-old"); [IO.Directory]::Delete("`$made-old") } catch {}
    try { [IO.Directory]::Move(`$made, `$data) } catch {
        foreach (`$file in 'agent.json', 'keep') { [IO.File]::Delete("`$made\`$file") }
        [IO.Directory]::Delete(`$made)
        exit 1
    }
}
New-Item -ItemType Directory -Force `$shared | Out-Null
foreach (`$name in `$names) { Copy-Item "`$new\`$name.exe" `$shared -Force }
Set-ItemProperty 'HKLM:\$run' 'Sidelong agent' "``"`$shared\sidelong-agentw.exe``" run"
if (Get-NetFirewallRule -Name 'sidelong-agent*' -ErrorAction SilentlyContinue) {
$((Get-FirewallScript $shared) -join "`n")
}
@'
`$data = "`$env:ProgramData\sidelong-agent"
# A folder that a program is in can't be removed.
Set-Location `$env:SystemRoot
[Environment]::CurrentDirectory = `$env:SystemRoot
if (([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(544)) {
    `$ErrorActionPreference = 'Stop'
    Get-Process sidelong-agent, sidelong-agentw -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep 1
    Remove-NetFirewallRule -Name 'sidelong-agent*' -ErrorAction SilentlyContinue
    Remove-ItemProperty 'HKLM:\$run' 'Sidelong agent' -ErrorAction SilentlyContinue
    # As long as the file keep is there, no account can put a link in the folder's place, so only then are the files in it removed. The
    # programs go before it, because the installer trusts a settings' folder that's there with them.
    `$isOurs = (Test-Path "`$PSScriptRoot\sidelong-agentw.exe") -and (Test-Path "`$data\keep") -and -not ([IO.File]::GetAttributes(`$data) -band [IO.FileAttributes]::ReparsePoint)
    if (`$isOurs) {
        foreach (`$file in [IO.Directory]::GetFiles(`$data)) {
            if ((Split-Path -Leaf `$file) -ne 'keep') { [IO.File]::SetAttributes(`$file, 'Normal'); [IO.File]::Delete(`$file) }
        }
    }
    Remove-Item "`$PSScriptRoot\sidelong-agent*.exe" -Force
    if (`$isOurs) { [IO.File]::Delete("`$data\keep") }
    if (Test-Path `$data) { [IO.Directory]::Delete(`$data) }
    Remove-Item `$PSScriptRoot -Recurse -Force
} elseif (`$args -contains 'again') {
    exit 1
} else {
    Start-Process powershell -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "``"`$PSCommandPath``"", 'again'
    if ((Test-Path `$PSCommandPath) -or (Test-Path `$data)) { Write-Host 'It''s still there. Removing it needs an administrator, and nothing may be using it.'; return }
    # This account's log. The other accounts keep theirs.
    Remove-Item (Join-Path `$env:APPDATA 'sidelong-agent') -Recurse -Force -ErrorAction SilentlyContinue
}
'@ | Set-Content -Encoding UTF8 "`$shared\uninstall.ps1"
"@
            Write-Host 'Windows asks you for an administrator, to install it for all accounts.'
            Invoke-Elevated $script
            # The one that was there for this account alone.
            Remove-ItemProperty "HKCU:\$run" 'Sidelong agent' -ErrorAction SilentlyContinue
            Remove-Item $own, (Join-Path $env:APPDATA 'sidelong-agent\agent.json*') -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host 'In the other accounts it starts when they sign in. One that is signed in now has to sign out and in again, or restart the PC.'
        } else {
            Get-Process $names -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$own\*" } | Stop-Process -Force
            Start-Sleep -Milliseconds 300
            New-Item -ItemType Directory -Force $own | Out-Null
            foreach ($name in $names) { Copy-Item (Join-Path $new "$name.exe") $own -Force }
            # The rules are the agent's for all accounts, if that's there by then.
            @"
if (-not (Test-Path $(Quote (Join-Path $shared 'sidelong-agentw.exe'))) -and (Get-NetFirewallRule -Name 'sidelong-agent*' -ErrorAction SilentlyContinue)) {
    try { Start-Process powershell -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', "Remove-NetFirewallRule -Name 'sidelong-agent*'" } catch {}
}
Get-Process sidelong-agent, sidelong-agentw -ErrorAction SilentlyContinue | Where-Object { `$_.Path -like $(Quote "$own\*") } | Stop-Process -Force
Start-Sleep -Milliseconds 300
Remove-ItemProperty 'HKCU:\$run' 'Sidelong agent' -ErrorAction SilentlyContinue
Remove-Item (Join-Path `$env:APPDATA 'sidelong-agent') -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item $(Quote $own) -Recurse -Force
"@ | Set-Content -Encoding UTF8 (Join-Path $own 'uninstall.ps1')
        }
    } finally {
        Remove-Item $new -Recurse -Force -ErrorAction SilentlyContinue
    }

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
}
