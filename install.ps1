#Requires -Version 5.1
<#
.SYNOPSIS
    Hermes Stack installer for Windows.

.DESCRIPTION
    Installs OpenCode v2, Hermes Agent, Hermes WebUI (via WSL when available),
    Tailscale and Handy. Safe to rerun: existing components are skipped unless
    -Force is used.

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
    [switch]$NoPath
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
# OpenCode v2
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

function Install-OpenCode {
    $binDir = Join-Path $env:USERPROFILE '.opencode\bin'
    $exe = Join-Path $binDir 'opencode.exe'

    if ((Test-Path $exe) -and -not $Force) {
        Write-Step "OpenCode already installed: $exe"
        Add-UserPath $binDir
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
# Hermes WebUI
# ---------------------------------------------------------------------------
function Get-WslDistros {
    if (-not (Test-Command 'wsl.exe')) { return @() }

    $oldUtf8 = $env:WSL_UTF8
    $env:WSL_UTF8 = '1'
    try {
        $output = & wsl.exe -l -q 2>$null
        $code = $LASTEXITCODE
        if ($code -ne 0) { return @() }
        return @(
            $output |
                ForEach-Object { "$_".Trim([char]0xFEFF, ' ', "`t", "`r") } |
                Where-Object { $_ }
        )
    } catch {
        return @()
    } finally {
        if ($null -eq $oldUtf8) {
            Remove-Item Env:WSL_UTF8 -ErrorAction SilentlyContinue
        } else {
            $env:WSL_UTF8 = $oldUtf8
        }
    }
}

function Install-WebUIInWsl {
    Write-Step "WSL found; installing Hermes WebUI inside WSL..."
    $inner = "curl -fsSL '$script:RepoRaw/install.sh' | bash -s -- --only webui"
    if ($SkipWebUIStart) { $inner += ' --no-start' }

    if ($DryRun) {
        Write-Host "  [dry-run] wsl.exe bash -lc `"$inner`""
        return
    }

    & wsl.exe bash -lc $inner
    $code = $LASTEXITCODE
    if ($code -ne 0) { throw "WebUI installation inside WSL failed (exit $code)" }
    Write-Ok "Hermes WebUI installed in WSL"
    if (-not $SkipWebUIStart) {
        Write-Ok "Open http://127.0.0.1:8787"
    }
}

function Find-AgentPython {
    $candidates = New-Object System.Collections.ArrayList
    $hermesRoots = @((Join-Path $env:LOCALAPPDATA 'hermes'), (Join-Path $env:USERPROFILE '.hermes'))

    foreach ($hermesRoot in $hermesRoots) {
        foreach ($relative in @(
            'hermes-agent\venv\Scripts\python.exe',
            'hermes-agent\.venv\Scripts\python.exe',
            'venv\Scripts\python.exe',
            '.venv\Scripts\python.exe'
        )) {
            [void]$candidates.Add((Join-Path $hermesRoot $relative))
        }
        $venvs = Join-Path $hermesRoot 'venvs'
        if (Test-Path $venvs) {
            Get-ChildItem -Path $venvs -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                [void]$candidates.Add((Join-Path $_.FullName 'Scripts\python.exe'))
                [void]$candidates.Add((Join-Path $_.FullName 'venv\Scripts\python.exe'))
            }
        }
    }

    foreach ($candidate in $candidates) {
        if (-not (Test-Path $candidate)) { continue }
        try {
            & $candidate -c "import hermes_cli" 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) { return $candidate }
        } catch { }
    }
    return $null
}

function Install-NativeWebUI {
    $agentPython = Find-AgentPython
    if (-not $agentPython) { return $false }

    $repo = Join-Path $env:USERPROFILE 'hermes-webui'
    if ($DryRun) {
        Write-Host "  [dry-run] clone or update $repo"
        Write-Host "  [dry-run] $agentPython -m pip install -r $repo\requirements.txt"
        if ($SkipWebUIStart) {
            Write-Host "  [dry-run] install WebUI without starting it"
        } else {
            Write-Host "  [dry-run] start WebUI from $repo\start.ps1"
        }
        return $true
    }

    Ensure-Git

    if (Test-Path (Join-Path $repo '.git')) {        Write-Step "Using existing checkout: $repo"
        if ($Force) {
            & git -c http.version=HTTP/1.1 -C $repo pull --ff-only
            if ($LASTEXITCODE -ne 0) { Write-Warn "git pull failed; using existing checkout" }
        }
    } else {
        Write-Step "Cloning Hermes WebUI to $repo..."
        $oldPrompt = $env:GIT_TERMINAL_PROMPT
        $env:GIT_TERMINAL_PROMPT = '0'
        try {
            & git -c http.version=HTTP/1.1 clone --depth 1 https://github.com/nesquena/hermes-webui.git $repo
            if ($LASTEXITCODE -ne 0) { throw "git clone failed" }
        } finally {
            if ($null -eq $oldPrompt) {
                Remove-Item Env:GIT_TERMINAL_PROMPT -ErrorAction SilentlyContinue
            } else {
                $env:GIT_TERMINAL_PROMPT = $oldPrompt
            }
        }
    }

    Write-Step "Installing WebUI Python dependencies into the Hermes environment..."
    & $agentPython -m pip install --disable-pip-version-check -q -r (Join-Path $repo 'requirements.txt')
    if ($LASTEXITCODE -ne 0) { throw "pip install failed" }

    $launcher = Join-Path $repo 'start-hermes-webui.cmd'
    $content = "@echo off`r`nset `"HERMES_WEBUI_PYTHON=$agentPython`"`r`npowershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%~dp0start.ps1`" %*`r`n"
    Set-Content -Path $launcher -Value $content -Encoding ASCII

    if (-not $SkipWebUIStart) {
        Write-Step "Starting WebUI..."
        $log = Join-Path (Join-Path $env:LOCALAPPDATA 'hermes') 'webui.log'
        Start-Process -FilePath 'cmd.exe' -ArgumentList @('/c', "`"$launcher`"") `
            -WindowStyle Hidden -RedirectStandardOutput $log -RedirectStandardError "$log.err"

        $healthy = $false
        for ($i = 0; $i -lt 30; $i++) {
            try {
                Invoke-WebRequest -Uri 'http://127.0.0.1:8787/health' -UseBasicParsing -TimeoutSec 2 | Out-Null
                $healthy = $true
                break
            } catch {
                Start-Sleep -Seconds 1
            }
        }
        if ($healthy) {
            Write-Ok "WebUI is running: http://127.0.0.1:8787"
        } else {
            Write-Warn "WebUI did not answer /health within 30s. Log: $log"
        }
    } else {
        Write-Step "WebUI installed (not started): $launcher"
    }
    return $true
}

function Install-WebUI {
    if ($NoWebUI) {
        Write-Step "WebUI skipped (-NoWebUI)"
        return
    }

    $distros = @(Get-WslDistros)
    if ($distros.Count -gt 0) {
        Install-WebUIInWsl
        return
    }

    Write-Warn "No WSL distribution found."
    if (Install-NativeWebUI) { return }

    throw "Hermes WebUI officially requires Linux, macOS or WSL2 on Windows. Run 'wsl --install -d Ubuntu', reboot, then rerun this installer (or use -NoWebUI)."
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
if (Test-Wants 'hermes')    { Invoke-Component -Name 'Hermes Agent' -Action { Install-Hermes } }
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
