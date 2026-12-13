"""Windows installer checks. No installs, task registration, or user PATH edits."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
POWERSHELL = shutil.which("powershell.exe") or shutil.which("pwsh")
SCRATCH = Path(os.environ.get("LOCALAPPDATA", str(Path.home()))) / "hermes/cache/scratch" if os.name == "nt" else Path(os.environ.get("TMPDIR", str(Path.home() / ".cache")))
SCRATCH.mkdir(parents=True, exist_ok=True)


@unittest.skipUnless(POWERSHELL, "PowerShell is required")
class WindowsInstallerTests(unittest.TestCase):
    def powershell(self, script):
        assert POWERSHELL is not None
        with tempfile.TemporaryDirectory(prefix="stack-test-", dir=SCRATCH) as tmp:
            path = Path(tmp) / "test.ps1"
            path.write_text(script, encoding="utf-8-sig")
            return subprocess.run(
                [POWERSHELL, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(path)],
                cwd=ROOT, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=45,
            )

    def invoke(self, arguments):
        return self.powershell(f"& '{ROOT / 'install.ps1'}' {arguments}\nexit $LASTEXITCODE\n")

    def test_dry_run_does_not_download_or_register_anything(self):
        result = self.powershell(f"""
$ErrorActionPreference = 'Stop'
function Invoke-RestMethod {{ throw 'NETWORK_USED_IN_DRY_RUN' }}
function Invoke-WebRequest {{ throw 'NETWORK_USED_IN_DRY_RUN' }}
function Register-ScheduledTask {{ throw 'TASK_REGISTERED_IN_DRY_RUN' }}
& '{ROOT / 'install.ps1'}' -DryRun
exit $LASTEXITCODE
""")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("NETWORK_USED_IN_DRY_RUN", result.stdout + result.stderr)
        self.assertNotIn("TASK_REGISTERED_IN_DRY_RUN", result.stdout + result.stderr)
        self.assertIn("[dry-run]", result.stdout)

    def test_unknown_component_is_rejected(self):
        result = self.invoke("-Only typo -DryRun")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("Unknown component", result.stdout + result.stderr)

    def load_functions(self):
        # Parse functions without executing installer main or loading user config.
        return f"""
$ErrorActionPreference = 'Stop'
$tokens = $null; $parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile('{ROOT / 'install.ps1'}', [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) {{ throw ($parseErrors | Out-String) }}
$ast.FindAll({{ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }}, $false) | ForEach-Object {{ . ([scriptblock]::Create($_.Extent.Text)) }}
"""

    def test_login_task_uses_current_user_hidden_and_has_no_time_limit(self):
        with tempfile.TemporaryDirectory(prefix="stack task's space ", dir=SCRATCH) as tmp:
            escaped = tmp.replace("'", "''")
            result = self.powershell(self.load_functions() + f"""
$script:DryRun = $false
Import-Module ScheduledTasks
$script:NoAutostart = $false
$script:SkipWebUIStart = $true
$script:NoStart = $false
$global:SavedTask = $null
function Register-ScheduledTask {{ param($TaskName,$Action,$Trigger,$Principal,$Settings,$Description,[switch]$Force) $global:SavedTask = @{{ name=$TaskName; exe=$Action.Execute; args=$Action.Arguments; user=$Principal.UserId; logon=[string]$Principal.LogonType; limit=$Settings.ExecutionTimeLimit; multiple=[string]$Settings.MultipleInstances; workingDirectory=$Action.WorkingDirectory }} }}
function Start-ScheduledTask {{ throw 'UNEXPECTED_TASK_START' }}
function Get-ScheduledTask {{ param($TaskName,$ErrorAction) [pscustomobject]@{{ Actions = [pscustomobject]@{{ Arguments = $global:SavedTask.args }} }} }}
Register-StackLoginTask -Name 'HermesStack-Test' -Command @('C:/Program Files/Test/hermes.exe','gateway','run') -Directory '{escaped}' -DataHome '{escaped}' -StartNow $false -StartupDirectory '{escaped}'
$global:SavedTask | ConvertTo-Json -Compress
""")
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            row = json.loads(result.stdout.strip().splitlines()[-1])
            self.assertEqual(row["name"], "HermesStack-Test")
            self.assertEqual(row["logon"], "Interactive")
            self.assertIn("-WindowStyle Hidden", row["args"])
            self.assertIn("-NonInteractive", row["args"])
            self.assertEqual(row["limit"], "PT0S")
            self.assertEqual(row["multiple"], "IgnoreNew")
            self.assertEqual(Path(row["workingDirectory"]), Path(tmp))
            launcher = Path(tmp) / "HermesStack-Test.ps1"
            self.assertTrue(launcher.exists())
            source = launcher.read_text(encoding="utf-8-sig")
            self.assertIn("$env:HERMES_HOME", source)
            self.assertIn("gateway", source)
            self.assertIn("''", source)

    def test_no_autostart_dry_run_has_no_login_registration(self):
        result = self.invoke("-Only hermes -DryRun -NoAutostart")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("register login task", result.stdout)

    def test_gateway_autostart_never_requests_owner_replacement(self):
        for no_start in (False, True):
            with self.subTest(no_start=no_start):
                result = self.powershell(self.load_functions() + f"""
$NoAutostart = $false; $DryRun = $false; $NoStart = ${str(no_start).lower()}
function Find-HermesCommand {{ return 'C:/Program Files/Hermes/hermes.exe' }}
function Get-HermesHome {{ return 'C:/Hermes Data' }}
function Register-StackLoginTask {{
    param($Name, [string[]]$Command, $Directory, $DataHome, [bool]$StartNow)
    @{{ command=$Command; directory=$Directory; home=$DataHome; startNow=$StartNow }} | ConvertTo-Json -Compress
}}
Install-HermesAutostart
""")
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                task = json.loads(result.stdout.strip())
                # ensure may stop legacy owners; bare run refuses them without --replace.
                self.assertEqual(task["command"], ["C:/Program Files/Hermes/hermes.exe", "gateway", "run"])
                self.assertEqual(task["directory"].replace("\\", "/"), "C:/Program Files/Hermes")
                self.assertEqual(task["home"], "C:/Hermes Data")
                self.assertEqual(task["startNow"], not no_start)

    def test_gateway_dry_run_describes_login_registration(self):
        result = self.invoke("-Only hermes -DryRun")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("register login task", result.stdout)

    def test_existing_opencode_cli_is_exercised(self):
        result = self.powershell(self.load_functions() + """
$Force = $false; $DryRun = $false
function Test-Path { return $true }
function Add-UserPath { }
function Assert-OpenCodeCli { param($Executable) Write-Output 'CLI_VERSION_VERIFIED' }
Install-OpenCode
""")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("CLI_VERSION_VERIFIED", result.stdout)

    def test_native_webui_launcher_uses_managed_python_not_old_start_ps1(self):
        with tempfile.TemporaryDirectory(prefix='stack-native-', dir=SCRATCH) as tmp:
            escaped = tmp.replace("'", "''")
            result = self.powershell(self.load_functions() + f"""
$env:LOCALAPPDATA = '{escaped}'
$env:HERMES_WEBUI_DIR = '{escaped}'
$NoStart = $true; $SkipWebUIStart = $false; $NoAutostart = $true
function Ensure-Git {{ }}
function Find-WebUIBootstrapPython {{ return 'C:/managed/python.exe' }}
function Initialize-WebUIRuntime {{ param($Repo) [pscustomobject]@{{python='C:/managed/python.exe';agent='C:/agent'}} }}
function Test-Path {{ return $true }}
Install-NativeWebUI | Out-Null
""")
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            launcher = Path(tmp) / 'hermes-stack/startup/start-hermes-webui.ps1'
            generated = launcher.read_text(encoding='utf-8-sig')
            self.assertNotIn("start.ps1'", generated)
            self.assertIn('stack-webui.py', generated)
            self.assertIn("'-I'", generated)

    def test_webui_uses_native_runtime_instead_of_implicit_wsl(self):
        result = self.powershell(self.load_functions() + """
$DryRun = $false; $NoWebUI = $false
function Get-WslDistros { throw 'UNEXPECTED_WSL_SPLIT' }
function Install-NativeWebUI { Write-Host 'NATIVE_WEBUI_SELECTED'; return $true }
Install-WebUI
""")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('NATIVE_WEBUI_SELECTED', result.stdout)

    def test_webui_dry_run_never_requires_old_venv_or_wsl(self):
        result = self.powershell(self.load_functions() + """
$DryRun = $true; $NoAutostart = $false; $NoStart = $true; $SkipWebUIStart = $false; $NoWebUI = $false
function Get-WslDistros { throw 'WSL_DISCOVERY_IN_DRY_RUN' }
function Find-AgentPython { return $null }
Install-WebUI
""")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("[dry-run]", result.stdout)


if __name__ == "__main__":
    unittest.main()
