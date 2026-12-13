#Requires -Version 5.1
<#
.SYNOPSIS
    Hermes Stack installer for Windows.

.DESCRIPTION
    Installs OpenCode v2 CLI, Hermes Agent and native Windows Hermes WebUI,
    Tailscale and Handy. Configures hidden user-login startup for Hermes/WebUI.
    Safe to rerun: existing components are reused unless -Force is used.

.EXAMPLE
    irm https://raw.githubusercontent.com/airussianboss/hermes-stack/main/install.ps1 | iex

.EXAMPLE
    .\install.ps1 -Only opencode,hermes -NoWebUI
#>
[CmdletBinding()]
param(
    [string[]]$Only = 'all',
    [switch]$NoWebUI,
    [switch]$SkipWebUIStart,
    [switch]$Force,
    [switch]$DryRun,
    [switch]$NoPath,
    [switch]$NoAutostart,
    [switch]$NoStart
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
} catch { }

$script:RepoRaw = 'https://raw.githubusercontent.com/airussianboss/hermes-stack/main'
$script:Results = New-Object System.Collections.ArrayList
$script:Failed = 0
$script:Wanted = @(($Only -join ',') -split ',' | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
$validComponents = @('all', 'opencode', 'hermes', 'webui', 'tailscale', 'handy')
if ($script:Wanted.Count -eq 0) { throw 'At least one component is required.' }
foreach ($component in $script:Wanted) {
    if ($validComponents -notcontains $component) { throw "Unknown component: $component" }
}

# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------
function Write-Step { param([string]$Text) Write-Host "  -> $Text" }
function Write-Ok   { param([string]$Text) Write-Host "  OK   $Text" -ForegroundColor Green }
function Write-Warn { param([string]$Text) Write-Host "  WARN $Text" -ForegroundColor Yellow }
function Write-Err  { param([string]$Text) Write-Host "  ERR  $Text" -ForegroundColor Red }

function Invoke-Component {
    param([string]$Name, [scriptblock]$Action)
    Write-Host ""
    Write-Host "==> $Name" -ForegroundColor Cyan
    try {
        & $Action
        [void]$script:Results.Add([pscustomobject]@{ Name = $Name; Status = 'OK'; Detail = '' })
        Write-Host "  OK   $Name" -ForegroundColor Green
    } catch {
        [void]$script:Results.Add([pscustomobject]@{ Name = $Name; Status = 'FAIL'; Detail = $_.Exception.Message })
        Write-Err $_.Exception.Message
        $script:Failed++
    }
}

function Test-Command {
    param([string]$Name)
    return [bool](Get-Command $Name -ErrorAction SilentlyContinue)
}

function Test-Wants {
    param([string]$Name)
    if ($script:Wanted -contains 'all') { return $true }
    return ($script:Wanted -contains $Name.ToLowerInvariant())
}

function Test-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-Arm64 {
    return (($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') -or ($env:PROCESSOR_IDENTIFIER -like 'ARM*'))
}

# ---------------------------------------------------------------------------
# PATH
# ---------------------------------------------------------------------------
function Add-UserPath {
    param([string]$Directory)
    if ($NoPath -or [string]::IsNullOrWhiteSpace($Directory)) { return }

    $dir = [IO.Path]::GetFullPath($Directory).TrimEnd('\')
    if ($DryRun) {
        Write-Host "  [dry-run] add to PATH: $dir"
        return
    }

    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if ($null -eq $userPath) { $userPath = '' }

    $exists = $false
    foreach ($entry in @($userPath -split ';' | Where-Object { $_ })) {
        if ($entry.TrimEnd('\').Equals($dir, [StringComparison]::OrdinalIgnoreCase)) {
            $exists = $true
            break
        }
    }
    if (-not $exists) {
        if ($userPath.Trim().Length -gt 0) {
            [Environment]::SetEnvironmentVariable('Path', "$dir;$userPath", 'User')
        } else {
            [Environment]::SetEnvironmentVariable('Path', $dir, 'User')
        }
    }

    $inSession = $false
    foreach ($entry in @($env:Path -split ';' | Where-Object { $_ })) {
        if ($entry.TrimEnd('\').Equals($dir, [StringComparison]::OrdinalIgnoreCase)) {
            $inSession = $true
            break
        }
    }
    if (-not $inSession) { $env:Path = "$dir;$env:Path" }
}

function Update-SessionPath {
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @($machine, $user) | Where-Object { $_ }
    if ($parts.Count -gt 0) { $env:Path = ($parts -join ';') }
}

# ---------------------------------------------------------------------------
# Download / process helpers
# ---------------------------------------------------------------------------
function Invoke-Download {
    param([string]$Url, [string]$OutFile)
    if ($DryRun) {
        Write-Host "  [dry-run] download $Url"
        return
    }
    Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing
}

function Invoke-Process {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [switch]$AllowNonZero
    )
    if ($DryRun) {
        Write-Host "  [dry-run] $FilePath $($Arguments -join ' ')"
        return 0
    }
    $p = Start-Process -FilePath $FilePath -ArgumentList $Arguments -Wait -PassThru -NoNewWindow
    if (-not $AllowNonZero -and $p.ExitCode -ne 0) {
        throw "$FilePath exited with code $($p.ExitCode)"
    }
    return $p.ExitCode
}

function Get-WingetPath {
    $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $cmd = Get-Command winget -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Install-WingetPackage {
    param([string]$Id, [string]$Name)
    $winget = Get-WingetPath
    if (-not $winget) {
        throw "winget not found. Install 'App Installer' from the Microsoft Store, then rerun."
    }
    Write-Step "winget install $Id"
    $code = Invoke-Process -FilePath $winget -Arguments @(
        'install', '--id', $Id, '-e', '--source', 'winget',
        '--accept-source-agreements', '--accept-package-agreements',
        '--silent', '--disable-interactivity'
    ) -AllowNonZero
    # 0 = success, -1978335189 = already installed, 3010 = reboot required
    if ($code -ne 0 -and $code -ne -1978335189 -and $code -ne 3010) {
        throw "winget install $Id failed with exit code $code"
    }
    Update-SessionPath
    Write-Ok "$Name installed"
}

# ---------------------------------------------------------------------------
# Current-user login tasks (never store a password or start a visible terminal)
# ---------------------------------------------------------------------------
function ConvertTo-PowerShellLiteral {
    param([string]$Value)
    return "'" + $Value.Replace("'", "''") + "'"
}

function Get-HermesHome {
    if ($env:HERMES_HOME) { return [IO.Path]::GetFullPath($env:HERMES_HOME) }
    return (Join-Path $env:LOCALAPPDATA 'hermes')
}

function Find-HermesCommand {
    $launcher = Join-Path $env:LOCALAPPDATA 'hermes\bin\hermes.exe'
    if (Test-Path $launcher) { return $launcher }
    $launcher = Join-Path $env:LOCALAPPDATA 'hermes\bin\hermes.cmd'
    if (Test-Path $launcher) { return $launcher }
    $cmd = Get-Command hermes -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    throw 'Hermes launcher was not found. Install Hermes first.'
}

function Register-StackLoginTask {
    param(
        [string]$Name,
        [string[]]$Command,
        [string]$Directory,
        [string]$DataHome,
        [bool]$StartNow = $true,
        [string]$StartupDirectory = (Join-Path $env:LOCALAPPDATA 'hermes-stack\startup'),
        [string]$HealthUrl = ''
    )
    if ($NoAutostart) { return }
    if ($DryRun) {
        Write-Host "  [dry-run] register login task $Name (hidden, current user)"
        return
    }
    if (-not $Command -or -not (Test-Path $Directory)) { throw "Invalid task command or directory for $Name" }
    New-Item -ItemType Directory -Force -Path $StartupDirectory | Out-Null
    $launcher = Join-Path $StartupDirectory "$Name.ps1"
    $log = Join-Path $StartupDirectory "$Name.log"
    $lines = @(
        '$ErrorActionPreference = ''Stop''',
        ('$env:HERMES_HOME = ' + (ConvertTo-PowerShellLiteral $DataHome)),
        '$env:NO_PROXY = ''localhost,127.0.0.1,::1''',
        '$env:PYTHONUNBUFFERED = ''1''',
        ('Set-Location -LiteralPath ' + (ConvertTo-PowerShellLiteral $Directory))
    )
    if ($HealthUrl) {
        $lines += '$probe = [Net.WebRequest]::Create(' + (ConvertTo-PowerShellLiteral $HealthUrl) + ')'
        $lines += '$probe.Proxy = $null; $probe.Timeout = 2000'
        $lines += 'try { $response = $probe.GetResponse(); $response.Close(); exit 0 } catch { }'
    }
    $invocation = '& ' + (($Command | ForEach-Object { ConvertTo-PowerShellLiteral $_ }) -join ' ')
    $lines += ($invocation + ' *>> ' + (ConvertTo-PowerShellLiteral $log))
    $lines += 'exit $LASTEXITCODE'
    Set-Content -LiteralPath $launcher -Value ($lines -join "`r`n") -Encoding UTF8

    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $action = New-ScheduledTaskAction -Execute (Join-Path $PSHOME 'powershell.exe') `
        -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$launcher`"" `
        -WorkingDirectory $Directory
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
    Register-ScheduledTask -TaskName $Name -Action $action -Trigger $trigger -Principal $principal `
        -Settings $settings -Description 'Hermes Stack hidden startup after user login' -Force | Out-Null
    $saved = Get-ScheduledTask -TaskName $Name -ErrorAction Stop
    if ($saved.Actions.Arguments -ne $action.Arguments) { throw "Could not verify login task $Name" }
    Write-Ok "Login task configured: $Name"
    if ($StartNow) { Start-ScheduledTask -TaskName $Name }
}

function Install-HermesAutostart {
    if ($NoAutostart) { return }
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $name = "HermesStack-Gateway-$sid"
    if ($DryRun) {
        Write-Host "  [dry-run] register login task $name (Hermes gateway, hidden)"
        return
    }
    $command = Find-HermesCommand
    # Bare run leaves existing owners untouched; ensure can replace a legacy runtime.
    Register-StackLoginTask -Name $name -Command @($command, 'gateway', 'run') `
        -Directory (Split-Path $command) -DataHome (Get-HermesHome) -StartNow (-not $NoStart)
}

# ---------------------------------------------------------------------------
# OpenCode v2 CLI
# ---------------------------------------------------------------------------
function Find-GitBash {
    $candidates = @(
        'C:\Program Files\Git\bin\bash.exe',
        'C:\Program Files (x86)\Git\bin\bash.exe',
        (Join-Path $env:LOCALAPPDATA 'Programs\Git\bin\bash.exe')
    )
    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) { return $candidate }
    }
    return $null
}

function Install-OpenCodeViaBash {
    $bash = Find-GitBash
    if (-not $bash) {
        Write-Step "Git Bash not found; installing Git..."
        Install-WingetPackage -Id 'Git.Git' -Name 'Git'
        $bash = Find-GitBash
    }
    if (-not $bash) { throw "Git Bash not found; install Git for Windows and rerun." }

    $code = Invoke-Process -FilePath $bash -Arguments @(
        '-lc', 'curl -fsSL https://opencode.ai/v2/install | bash'
    ) -AllowNonZero
    if ($code -ne 0) { throw "OpenCode installer failed with exit code $code" }
    Add-UserPath (Join-Path $env:USERPROFILE '.opencode\bin')
}

function Assert-OpenCodeCli {
    param([string]$Executable)
    if ($DryRun) { return }
    $version = & $Executable --version
    if ($LASTEXITCODE -ne 0 -or "$version" -notmatch '(?i)(?:opencode\s+v?)?2\.') {
        throw "OpenCode v2 CLI verification failed: $Executable"
    }
    Write-Ok "OpenCode CLI verified: $version"
}

function Install-OpenCode {
    $binDir = Join-Path $env:USERPROFILE '.opencode\bin'
    $exe = Join-Path $binDir 'opencode.exe'

    if ((Test-Path $exe) -and -not $Force) {
        Write-Step "OpenCode already installed: $exe"
        Add-UserPath $binDir
        Assert-OpenCodeCli $exe
        return
    }
    if ($DryRun) {
        Write-Host "  [dry-run] install OpenCode v2 into $binDir"
        return
    }

    $tmp = Join-Path $env:TEMP ("opencode-" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null

    try {
        try {
            $meta = Invoke-RestMethod -Uri 'https://opencode.ai/update/api/latest/cli/npm' -UseBasicParsing
            $version = $meta.version
            $package = $meta.metadata.package
            if ([string]::IsNullOrWhiteSpace($package)) { $package = '@opencode/cli' }
            $scope = $package -replace '/cli$', ''

            $target = if (Test-Arm64) { 'windows-arm64' } else { 'windows-x64' }
            $packageName = "cli-$target"
            $url = "https://registry.npmjs.org/$scope%2f$packageName/-/$packageName-$version.tgz"

            Write-Step "Downloading OpenCode $version ($target)..."
            $tgz = Join-Path $tmp 'opencode.tgz'
            Invoke-Download -Url $url -OutFile $tgz

            $tar = $null
            $tarCmd = Get-Command tar.exe -ErrorAction SilentlyContinue
            if ($tarCmd) { $tar = $tarCmd.Source }
            if (-not $tar) {
                $tarCmd = Get-Command tar -ErrorAction SilentlyContinue
                if ($tarCmd) { $tar = $tarCmd.Source }
            }
            if (-not $tar) { throw "tar.exe not found (requires Windows 10 1803+)" }

            & $tar -xzf $tgz -C $tmp
            if ($LASTEXITCODE -ne 0) { throw "Could not extract OpenCode archive" }

            $source = Join-Path $tmp 'package\bin\opencode.exe'
            if (-not (Test-Path $source)) { throw "opencode.exe not found in the archive" }

            New-Item -ItemType Directory -Force -Path $binDir | Out-Null
            Copy-Item -Path $source -Destination $exe -Force

            $shim = "@echo off`r`n`"%~dp0opencode.exe`" %*`r`nexit /b %errorlevel%`r`n"
            Set-Content -Path (Join-Path $binDir 'opencode2.cmd') -Value $shim -Encoding ASCII

            Write-Ok "OpenCode installed: $exe"
        } catch {
            Write-Warn "npm package method failed: $($_.Exception.Message)"
            Write-Step "Falling back to the official Git Bash installer..."
            Install-OpenCodeViaBash
        }
    } finally {
        Remove-Item -Path $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }

    Add-UserPath $binDir
    Assert-OpenCodeCli $exe
}

# ---------------------------------------------------------------------------
# Hermes Agent
# ---------------------------------------------------------------------------
function Install-Hermes {
    $hermesHome = Join-Path $env:LOCALAPPDATA 'hermes'
    $binDir = Join-Path $hermesHome 'bin'
    $hermesExe = Join-Path $binDir 'hermes.exe'
    $hermesCmd = Join-Path $binDir 'hermes.cmd'

    if (((Test-Path $hermesExe) -or (Test-Path $hermesCmd)) -and -not $Force) {
        Write-Step "Hermes Agent already installed: $binDir"
        Add-UserPath $binDir
        return
    }
    if ($DryRun) {
        Write-Host "  [dry-run] run Hermes Agent install.ps1 -NonInteractive"
        return
    }

    Write-Step "Downloading Hermes Agent installer..."
    $tmp = Join-Path $env:TEMP ("hermes-install-" + [Guid]::NewGuid().ToString('N') + ".ps1")
    Invoke-Download -Url 'https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.ps1' -OutFile $tmp

    try {
        Write-Step "Running Hermes Agent installer (non-interactive)..."
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $tmp -NonInteractive
        $code = $LASTEXITCODE
        if ($code -ne 0) { throw "Hermes installer exited with code $code" }
    } finally {
        Remove-Item -Path $tmp -Force -ErrorAction SilentlyContinue
    }

    Add-UserPath $binDir
    Update-SessionPath

    if (-not ((Test-Path $hermesExe) -or (Test-Path $hermesCmd))) {
        throw "hermes command not found in $binDir after installation"
    }
    Write-Ok "Hermes Agent installed: $binDir"
}

# ---------------------------------------------------------------------------
# Git (needed for WebUI)
# ---------------------------------------------------------------------------
function Ensure-Git {
    if (Test-Command 'git') { return }
    if ($DryRun) {
        Write-Host "  [dry-run] install Git (Git.Git)"
        return
    }
    Install-WingetPackage -Id 'Git.Git' -Name 'Git'
    Update-SessionPath
    if (-not (Test-Command 'git')) {
        throw "git not found after installation; open a new terminal and rerun"
    }
}

# ---------------------------------------------------------------------------
# Hermes WebUI (native, sharing this Windows Hermes home)
# ---------------------------------------------------------------------------
function Find-WebUIBootstrapPython {
    $hermes = Find-HermesCommand
    $composed = & $hermes pm env python
    if ($LASTEXITCODE -eq 0) {
        try {
            $paths = (($composed -join "`n") | ConvertFrom-Json).PATH -split ';'
            foreach ($path in $paths) {
                $candidate = Join-Path $path 'python.exe'
                if (Test-Path $candidate) { return $candidate }
            }
        } catch { }
    }
    foreach ($name in @('python3', 'python')) {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue
        if ($cmd) { return $cmd.Source }
    }
    throw 'Python for WebUI bootstrap was not found. Run hermes pm doctor.'
}

function Initialize-WebUIRuntime {
    param([string]$Repo)
    $python = Find-WebUIBootstrapPython
    $tempRoot = if ($env:TMPDIR) { $env:TMPDIR } else { $env:TEMP }
    $probe = Join-Path $tempRoot ('stack-webui-prepare-' + [Guid]::NewGuid().ToString('N') + '.py')
    $source = @'
import importlib.util, json, pathlib, sys
root = pathlib.Path(sys.argv[1]).resolve()
sys.path.insert(0, str(root))
spec = importlib.util.spec_from_file_location('bootstrap', root / 'bootstrap.py')
bootstrap = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bootstrap)
agent = bootstrap.discover_agent_dir()
if agent is None:
    raise RuntimeError('Hermes Agent was not found. Install the hermes component first.')
python = bootstrap.ensure_python_has_webui_deps(bootstrap.discover_launcher_python(agent), agent)
print('STACK_RUNTIME_JSON=' + json.dumps({'python': python, 'agent': str(agent)}))
'@
    try {
        Set-Content -LiteralPath $probe -Value $source -Encoding UTF8
        $output = & $python $probe $Repo
        if ($LASTEXITCODE -ne 0) { throw 'WebUI runtime import/dependency check failed.' }
        $runtimeLine = @($output | Where-Object { "$_".StartsWith('STACK_RUNTIME_JSON=') }) | Select-Object -Last 1
        if (-not $runtimeLine) { throw 'WebUI did not report its prepared runtime.' }
        $runtime = "$runtimeLine".Substring('STACK_RUNTIME_JSON='.Length) | ConvertFrom-Json
        if (-not (Test-Path $runtime.python) -or -not (Test-Path $runtime.agent)) {
            throw 'WebUI runtime returned missing paths.'
        }
        return $runtime
    } finally {
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
    }
}

function Test-WebUIHealth {
    try {
        $request = [Net.WebRequest]::Create('http://127.0.0.1:8787/health')
        $request.Proxy = $null
        $request.Timeout = 2000
        $response = $request.GetResponse()
        $response.Close()
        return $true
    } catch { return $false }
}

function Install-NativeWebUI {
    $repo = if ($env:HERMES_WEBUI_DIR) { [IO.Path]::GetFullPath($env:HERMES_WEBUI_DIR) } else { Join-Path $env:USERPROFILE 'hermes-webui' }
    Ensure-Git
    if (Test-Path (Join-Path $repo '.git')) {
        Write-Step "Using existing checkout: $repo"
        if ($Force) {
            & git -c http.version=HTTP/1.1 -C $repo pull --ff-only
            if ($LASTEXITCODE -ne 0) { throw 'WebUI git pull failed; existing checkout was preserved.' }
        }
    } else {
        Write-Step "Cloning Hermes WebUI to $repo..."
        $oldPrompt = $env:GIT_TERMINAL_PROMPT
        $env:GIT_TERMINAL_PROMPT = '0'
        try {
            & git -c http.version=HTTP/1.1 clone --depth 1 https://github.com/nesquena/hermes-webui.git $repo
            if ($LASTEXITCODE -ne 0) { throw 'WebUI git clone failed.' }
        } finally {
            if ($null -eq $oldPrompt) { Remove-Item Env:GIT_TERMINAL_PROMPT -ErrorAction SilentlyContinue }
            else { $env:GIT_TERMINAL_PROMPT = $oldPrompt }
        }
    }
    if (-not (Test-Path (Join-Path $repo 'start.ps1'))) { throw 'The WebUI checkout has no native start.ps1. Update it with -Force.' }
    Write-Step 'Preparing WebUI runtime with upstream bootstrap helpers (no pip into Hermes)...'
    $runtime = Initialize-WebUIRuntime $repo
    $startup = Join-Path $env:LOCALAPPDATA 'hermes-stack\startup'
    New-Item -ItemType Directory -Force -Path $startup | Out-Null
    $bootstrap = Join-Path $startup 'stack-webui.py'
    $bootstrapCode = @'
import os, pathlib, runpy, sys
agent = pathlib.Path(os.environ['HERMES_WEBUI_AGENT_DIR'])
sys.path.insert(0, str(agent))
import hermes_bootstrap
if '--check' in sys.argv:
    from run_agent import AIAgent
    import yaml, cryptography
    print('STACK_WEBUI_RUNTIME_OK')
else:
    root = pathlib.Path(sys.argv[1]).resolve()
    sys.path.insert(0, str(root))
    sys.argv = [str(root / 'server.py')]
    runpy.run_path(sys.argv[0], run_name='__main__')
'@
    Set-Content -LiteralPath $bootstrap -Value $bootstrapCode -Encoding UTF8
    $launcher = Join-Path $startup 'start-hermes-webui.ps1'
    $lines = @(
        '$ErrorActionPreference = ''Stop''',
        ('$env:HERMES_HOME = ' + (ConvertTo-PowerShellLiteral (Get-HermesHome))),
        ('$env:HERMES_WEBUI_PYTHON = ' + (ConvertTo-PowerShellLiteral $runtime.python)),
        ('$env:HERMES_WEBUI_AGENT_DIR = ' + (ConvertTo-PowerShellLiteral $runtime.agent)),
        '$env:HERMES_WEBUI_HOST = ''127.0.0.1''',
        '$env:HERMES_WEBUI_PORT = ''8787''',
        '$env:HERMES_WEBUI_AUTO_INSTALL = ''0''',
        '$env:NO_PROXY = ''localhost,127.0.0.1,::1''',
        '$probe = [Net.WebRequest]::Create(''http://127.0.0.1:8787/health''); $probe.Proxy = $null; $probe.Timeout = 2000',
        'try { $response = $probe.GetResponse(); $response.Close(); exit 0 } catch { }',
        ('& ' + (ConvertTo-PowerShellLiteral (Find-WebUIBootstrapPython)) + " '-I' " + (ConvertTo-PowerShellLiteral $bootstrap) + ' ' + (ConvertTo-PowerShellLiteral $repo)),
        'exit $LASTEXITCODE'
    )
    Set-Content -LiteralPath $launcher -Value ($lines -join "`r`n") -Encoding UTF8
    $startNow = -not ($NoStart -or $SkipWebUIStart)
    if (-not $NoAutostart) {
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        Register-StackLoginTask -Name "HermesStack-WebUI-$sid" -Command @(
            (Join-Path $PSHOME 'powershell.exe'), '-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', $launcher
        ) -Directory $repo -DataHome (Get-HermesHome) -StartNow $startNow
    } elseif ($startNow -and -not (Test-WebUIHealth)) {
        Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') `
            -ArgumentList "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$launcher`"" `
            -WorkingDirectory $repo -WindowStyle Hidden `
            -RedirectStandardOutput (Join-Path $startup 'webui.log') -RedirectStandardError (Join-Path $startup 'webui.err.log') | Out-Null
    }
    if ($startNow) {
        $healthy = $false
        for ($i = 0; $i -lt 45; $i++) {
            if (Test-WebUIHealth) { $healthy = $true; break }
            Start-Sleep -Seconds 1
        }
        if (-not $healthy) { throw "WebUI did not become healthy. Check logs in $startup" }
        Write-Ok 'WebUI is running: http://127.0.0.1:8787'
    } else {
        Write-Step "WebUI prepared, not started: $launcher"
    }
    return $true
}

function Install-WebUI {
    if ($NoWebUI) { Write-Step 'WebUI skipped (-NoWebUI)'; return }
    if ($DryRun) {
        Write-Host '  [dry-run] prepare native Hermes WebUI with upstream runtime checks'
        if (-not $NoAutostart) { Write-Host '  [dry-run] register login task for Hermes WebUI (hidden)' }
        return
    }
    if (Install-NativeWebUI) { return }
    throw 'Native Hermes WebUI installation failed.'
}

# ---------------------------------------------------------------------------
# Tailscale
# ---------------------------------------------------------------------------
function Test-TailscaleInstalled {
    if (Test-Command 'tailscale') { return $true }
    return (Test-Path 'C:\Program Files\Tailscale\tailscale.exe')
}

function Install-Tailscale {
    if ((Test-TailscaleInstalled) -and -not $Force) {
        Write-Step "Tailscale already installed"
        Add-UserPath 'C:\Program Files\Tailscale'
        return
    }

    Install-WingetPackage -Id 'Tailscale.Tailscale' -Name 'Tailscale'
    Add-UserPath 'C:\Program Files\Tailscale'
    Write-Step "After installation run: tailscale up"
}

# ---------------------------------------------------------------------------
# Handy
# ---------------------------------------------------------------------------
function Install-HandyMsiFallback {
    $arch = if (Test-Arm64) { 'arm64' } else { 'x64' }
    Write-Step "Resolving latest Handy release from GitHub..."
    $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/cjpais/handy/releases/latest' `
        -Headers @{ 'User-Agent' = 'hermes-stack-installer' } -UseBasicParsing

    $asset = $release.assets | Where-Object { $_.name -match "Handy_.*_${arch}_en-US\.msi$" } | Select-Object -First 1
    $isMsi = $true
    if (-not $asset) {
        $asset = $release.assets | Where-Object { $_.name -match "Handy_.*_${arch}-setup\.exe$" } | Select-Object -First 1
        $isMsi = $false
    }
    if (-not $asset) { throw "No Handy installer found for $arch" }

    $installer = Join-Path $env:TEMP $asset.name
    Invoke-Download -Url $asset.browser_download_url -OutFile $installer

    if ($DryRun) {
        Write-Host "  [dry-run] install $installer"
        return
    }

    if ($isMsi) {
        $p = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/i', "`"$installer`"", '/qn', '/norestart') -Wait -PassThru -Verb RunAs
    } else {
        $p = Start-Process -FilePath $installer -ArgumentList @('/S') -Wait -PassThru -Verb RunAs
    }
    if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) {
        throw "Handy installer exited with code $($p.ExitCode)"
    }
}

function Test-HandyInstalled {
    return (Test-Path (Join-Path $env:LOCALAPPDATA 'Handy\handy.exe'))
}

function Install-Handy {
    if ((Test-HandyInstalled) -and -not $Force) {
        Write-Step "Handy already installed"
        return
    }
    try {
        Install-WingetPackage -Id 'cjpais.Handy' -Name 'Handy'
        return
    } catch {
        Write-Warn "winget install failed: $($_.Exception.Message)"
        Write-Step "Trying the official GitHub release..."
    }
    Install-HandyMsiFallback
    Write-Ok "Handy installed"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "Hermes Stack installer" -ForegroundColor White
Write-Host "  Windows/$([Environment]::OSVersion.VersionString)"
Write-Host "  Components: $Only"
if (-not (Test-Admin)) {
    Write-Host "  Note: some installers will show a UAC prompt." -ForegroundColor DarkGray
}
Write-Host ""

if (Test-Wants 'opencode')  { Invoke-Component -Name 'OpenCode'     -Action { Install-OpenCode } }
if (Test-Wants 'hermes')    { Invoke-Component -Name 'Hermes Agent' -Action { Install-Hermes; Install-HermesAutostart } }
if (Test-Wants 'webui')     { Invoke-Component -Name 'Hermes WebUI' -Action { Install-WebUI } }
if (Test-Wants 'tailscale') { Invoke-Component -Name 'Tailscale'    -Action { Install-Tailscale } }
if (Test-Wants 'handy')     { Invoke-Component -Name 'Handy'        -Action { Install-Handy } }

Add-UserPath (Join-Path $env:USERPROFILE '.opencode\bin')
Add-UserPath (Join-Path $env:LOCALAPPDATA 'hermes\bin')

Write-Host ""
Write-Host "===== Summary =====" -ForegroundColor White
foreach ($item in $script:Results) {
    if ($item.Status -eq 'OK') {
        Write-Host "  OK   $($item.Name)" -ForegroundColor Green
    } else {
        Write-Host "  FAIL $($item.Name): $($item.Detail)" -ForegroundColor Red
    }
}

Write-Host ""
Write-Host "Next steps:" -ForegroundColor White
Write-Host "  hermes setup      # choose a provider/model and finish Hermes onboarding"
Write-Host "  tailscale up      # log in to Tailscale"
Write-Host "  opencode          # start OpenCode"
Write-Host "  WebUI             # http://127.0.0.1:8787"
Write-Host ""
Write-Host "Open a new terminal so PATH changes apply." -ForegroundColor DarkGray

if ($script:Failed -gt 0) {
    Write-Host ""
    Write-Host "Some components failed. See the summary above." -ForegroundColor Yellow
    exit 1
}
