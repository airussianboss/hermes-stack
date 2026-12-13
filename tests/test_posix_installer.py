"""Safe contract tests for install.sh with simulated external commands.

These exercise real Bash, not native systemd/launchd or downloaded installers.
Run: python3 -m unittest discover -s tests -p test_posix_installer.py -v
All HOME/config/service state is disposable; network/package/service tools are fake.
"""

from pathlib import Path
import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[1]
BASH = shutil.which("bash")

FAKE_COMMAND = r'''#!/usr/bin/env bash
set -eu
cmd="${0##*/}"
{ printf '%s' "$cmd"; printf '\t%s' "$@"; printf '\n'; } >> "$CALL_LOG"
case "$cmd" in
  uname)
    case "${1:-}" in -s) printf '%s\n' "${FAKE_OS:-Linux}";; -m) echo x86_64;; -r) echo "${FAKE_KERNEL:-6.8.0}";; esac ;;
  id) echo 1000 ;;
  python3)
    if [ "${1:-}" = -m ] && [ "${2:-}" = venv ]; then exit 0; fi
    if [[ "${1:-}" == */bootstrap.py ]]; then
      if [ "${2:-}" = --help ]; then echo '--foreground --host --no-browser --skip-agent-install'; fi
      exit "${FAKE_BOOTSTRAP_STATUS:-0}"
    fi
    if [ "${1:-}" = - ] && [ "${2:-}" = --prepare-webui ]; then
      input="$(cat)"
      [[ "$input" == *ensure_python_has_webui_deps* ]] || exit 96
      exit "${FAKE_PREPARE_STATUS:-0}"
    fi
    if command -v cygpath >/dev/null 2>&1; then
      converted=()
      for arg in "$@"; do
        case "$arg" in /[a-z]/*) arg="$(cygpath -m "$arg")" ;; esac
        converted+=("$arg")
      done
      exec "$REAL_PYTHON" "${converted[@]}"
    fi
    exec "$REAL_PYTHON" "$@" ;;
  curl)
    exit "${FAKE_CURL_STATUS:-22}" ;;
  git) exit 98 ;;
  hermes|opencode)
    if [ "${1:-}" = --version ]; then
      echo "$cmd test-version"
      exit "${FAKE_VERSION_STATUS:-0}"
    fi
    exit "${FAKE_GATEWAY_STATUS:-97}" ;;
  systemctl)
    case " $* " in
      *' show-environment '*) exit "${FAKE_SYSTEMD_STATUS:-0}" ;;
      *' is-active '*) [ -f "$SERVICE_STATE/active" ] ;;
      *' is-enabled '*) [ -f "$SERVICE_STATE/enabled" ] ;;
      *' enable '*) touch "$SERVICE_STATE/enabled" ;;
      *' start '*) touch "$SERVICE_STATE/active" ;;
      *) exit 0 ;;
    esac ;;
  launchctl)
    case "${1:-}" in
      print) [ -f "$SERVICE_STATE/loaded" ] ;;
      bootstrap) touch "$SERVICE_STATE/loaded" ;;
      *) exit 0 ;;
    esac ;;
  brew)
    exit 0 ;;
  sudo|apt-get|dnf|yum|pacman|loginctl|npm|npx|pip|uv|wget|tailscale|handy|nohup|open|osascript)
    echo "Forbidden external action: $cmd" >&2
    exit 99 ;;
esac
'''


@unittest.skipUnless(BASH, "Bash is required")
class PosixInstallerTests(unittest.TestCase):
    def setUp(self):
        scratch = Path(os.environ.get('LOCALAPPDATA', str(Path.home()))) / 'hermes/cache/scratch' if os.name == 'nt' else Path(os.environ.get('TMPDIR', '/tmp'))
        scratch.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(
            prefix="hermes-posix-test-", dir=scratch
        )
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.home = self.root / "home with spaces"
        self.bin = self.root / "fake-bin"
        self.home.mkdir()
        self.bin.mkdir()
        self.log = self.root / "calls.log"
        self.state = self.root / "service-state"
        self.state.mkdir()
        for name in (
            "uname", "id", "python3", "curl", "git", "systemctl", "launchctl",
            "brew", "sudo", "apt-get", "dnf", "yum", "pacman", "loginctl",
            "npm", "npx", "pip", "uv", "wget", "tailscale", "handy", "nohup",
            "open", "osascript",
        ):
            self.write_executable(self.bin / name, FAKE_COMMAND)
        essentials = ("SYSTEMROOT", "WINDIR", "COMSPEC", "PATHEXT", "SYSTEMDRIVE")
        self.env = {k: v for k, v in os.environ.items() if k.upper() in essentials}
        self.env.update(
            HOME=self.home.as_posix(),
            PATH=f"{self.bin.as_posix()}:/usr/bin:/bin",
            SHELL="/bin/bash",
            TMPDIR=self.root.as_posix(),
            XDG_CONFIG_HOME=(self.home / ".config").as_posix(),
            XDG_DATA_HOME=(self.home / ".local/share").as_posix(),
            CALL_LOG=self.log.as_posix(),
            SERVICE_STATE=self.state.as_posix(),
            REAL_PYTHON=__import__("sys").executable.replace("\\", "/"),
            MSYS_NO_PATHCONV="1",
            MSYS2_ARG_CONV_EXCL="*",
        )

    def write_executable(self, path, text):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8", newline="\n")
        path.chmod(0o755)
        return path

    def installed_hermes(self):
        return self.write_executable(self.home / ".local/bin/hermes", FAKE_COMMAND)

    def installed_webui(self):
        directory = self.home / "hermes-webui"
        (directory / ".git").mkdir(parents=True)
        (directory / "bootstrap.py").write_text("# simulated upstream entry point\n")
        return directory

    def calls(self, name=None):
        rows = [line.split("\t") for line in self.log.read_text().splitlines()] if self.log.exists() else []
        return [r for r in rows if name is None or r[0] == name]

    def run_installer(self, *args):
        assert BASH is not None
        return subprocess.run(
            [BASH, "--noprofile", "--norc", (REPO / "install.sh").as_posix(), *args],
            cwd=self.root, env=self.env, text=True, capture_output=True, timeout=30,
        )

    def assert_success(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_linux_gateway_enables_login_service_without_starting_now(self):
        launcher = self.installed_hermes()
        result = self.run_installer("--only", "hermes", "--no-start")
        self.assert_success(result)
        unit = self.home / ".config/systemd/user/hermes-gateway.service"
        self.assertTrue(unit.is_file(), result.stdout)
        text = unit.read_text()
        self.assertIn("WantedBy=default.target", text)
        self.assertIn("Type=simple", text)
        self.assertNotIn("venv/", text)
        self.assertTrue(any("enable" in c for c in self.calls("systemctl")))
        self.assertFalse(any("start" in c for c in self.calls("systemctl")))
        self.assertTrue(any("--version" in c for c in self.calls("hermes")))
        self.assertFalse(self.calls("loginctl"))
        self.assertFalse(self.calls("sudo"))
        self.assertTrue(launcher.is_file())
    def test_gateway_starts_once_and_wrapper_executes_verified_launcher(self):
        launcher = self.installed_hermes()
        for _ in range(2):
            self.assert_success(self.run_installer("--only", "hermes"))
        starts = [c for c in self.calls("systemctl") if "start" in c]
        self.assertEqual(len(starts), 1)
        wrapper = self.home / ".local/share/hermes-stack/hermes-gateway.sh"
        self.assertTrue(wrapper.is_file())
        text = wrapper.read_text()
        self.assertNotIn("API_KEY", text)
        self.env["OPENROUTER_API_KEY"] = "never-persist-this-secret"
        self.assert_success(self.run_installer("--only", "hermes", "--no-start"))
        self.assertNotIn("never-persist-this-secret", wrapper.read_text())
        # Executing only the generated wrapper hits our fake CLI, never Hermes.
        self.env["FAKE_GATEWAY_STATUS"] = "23"
        assert BASH is not None
        result = subprocess.run([BASH, wrapper.as_posix()], env=self.env,
                                capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 23, result.stdout + result.stderr)
        self.assertIn(["hermes", "gateway", "run"], self.calls("hermes"))
        self.assertTrue(launcher.is_file())

    def test_macos_gateway_installs_launchagent_but_defers_bootstrap(self):
        self.env["FAKE_OS"] = "Darwin"
        self.installed_hermes()
        result = self.run_installer("--only", "hermes", "--no-start")
        self.assert_success(result)
        plist = self.home / "Library/LaunchAgents/ai.hermes.gateway.plist"
        self.assertTrue(plist.is_file(), result.stdout)
        job = plistlib.loads(plist.read_bytes())
        self.assertEqual(job["Label"], "ai.hermes.gateway")
        self.assertEqual(job["ProgramArguments"][0], "/bin/bash")
        self.assertTrue(job["RunAtLoad"])
        self.assertEqual(job["KeepAlive"], {"SuccessfulExit": False})
        self.assertEqual(job["StandardOutPath"], str(self.home / ".local/share/hermes-stack/logs/hermes-gateway.log").replace("\\", "/"))
        self.assertFalse(self.calls("launchctl"))
        self.assertFalse(self.calls("systemctl"))

    def test_existing_linux_gateway_unit_and_wrapper_are_preserved(self):
        self.installed_hermes()
        unit = self.home / '.config/systemd/user/hermes-gateway.service'
        wrapper = self.home / '.local/share/hermes-stack/hermes-gateway.sh'
        unit.parent.mkdir(parents=True)
        wrapper.parent.mkdir(parents=True)
        unit.write_text('[Service]\nEnvironment=KEEP_ME=1\nExecStart=/custom/hermes gateway run\n')
        wrapper.write_text('#!/bin/bash\n# user wrapper must survive\n')
        before = (unit.read_bytes(), wrapper.read_bytes())
        self.assert_success(self.run_installer('--only', 'hermes', '--no-start'))
        self.assertEqual((unit.read_bytes(), wrapper.read_bytes()), before)
        self.assertFalse(any('daemon-reload' in row for row in self.calls('systemctl')))

    def test_existing_macos_gateway_plist_and_wrapper_are_preserved(self):
        self.env['FAKE_OS'] = 'Darwin'
        self.installed_hermes()
        plist = self.home / 'Library/LaunchAgents/ai.hermes.gateway.plist'
        plist.parent.mkdir(parents=True)
        original = plistlib.dumps({'Label': 'ai.hermes.gateway', 'ProgramArguments': ['/custom/hermes'], 'EnvironmentVariables': {'KEEP_ME': '1'}})
        plist.write_bytes(original)
        wrapper = self.home / '.local/share/hermes-stack/hermes-gateway.sh'
        wrapper.parent.mkdir(parents=True)
        wrapper.write_text('# preserve this wrapper\n')
        before = wrapper.read_bytes()
        self.assert_success(self.run_installer('--only', 'hermes', '--no-start'))
        self.assertEqual(plist.read_bytes(), original)
        self.assertEqual(wrapper.read_bytes(), before)
        self.assertFalse(self.calls('launchctl'))

    def test_autostart_opt_out_leaves_services_untouched(self):
        self.installed_hermes()
        result = self.run_installer("--only", "hermes", "--no-autostart", "--no-start")
        self.assert_success(result)
        self.assertFalse((self.home / ".config/systemd").exists())
        self.assertFalse((self.home / "Library/LaunchAgents").exists())
        self.assertFalse(self.calls("systemctl"))
        self.assertFalse(self.calls("launchctl"))
        self.assertFalse(any("gateway" in c for c in self.calls("hermes")))
    def test_existing_opencode_is_executed_for_version_verification(self):
        self.write_executable(self.home / '.opencode/bin/opencode', FAKE_COMMAND)
        self.assert_success(self.run_installer('--only', 'opencode', '--no-autostart'))
        self.assertTrue(any('--version' in row for row in self.calls('opencode')))

    def test_manual_webui_is_not_competed_with_by_a_new_service(self):
        self.installed_webui()
        self.env['FAKE_CURL_STATUS'] = '0'
        self.assert_success(self.run_installer('--only', 'webui'))
        self.assertTrue(self.calls('curl'))
        self.assertFalse(any('start' in row for row in self.calls('systemctl')))
        self.assertTrue((self.home / '.config/systemd/user/hermes-webui.service').exists())
        wrapper = self.home / '.local/share/hermes-stack/hermes-webui.sh'
        assert BASH is not None
        result = subprocess.run([BASH, wrapper.as_posix()], env=self.env,
                                capture_output=True, text=True, timeout=10)
        self.assert_success(result)
        self.assertFalse(any('--foreground' in row for row in self.calls('python3')))

    def test_manual_macos_webui_defers_launchagent_bootstrap(self):
        self.env['FAKE_OS'] = 'Darwin'
        self.env['FAKE_CURL_STATUS'] = '0'
        self.installed_webui()
        self.assert_success(self.run_installer('--only', 'webui'))
        self.assertTrue((self.home / 'Library/LaunchAgents/ai.hermes.webui.plist').exists())
        self.assertFalse(self.calls('launchctl'))
        self.assertTrue(self.calls('curl'))

    def test_webui_no_start_prepares_dependencies_and_schedules_foreground(self):
        directory = self.installed_webui()
        result = self.run_installer("--only", "webui", "--no-start")
        self.assert_success(result)
        self.assertTrue(any("--prepare-webui" in c for c in self.calls("python3")))
        self.assertFalse(any("start" in c for c in self.calls("systemctl")))
        wrapper = self.home / ".local/share/hermes-stack/hermes-webui.sh"
        self.assertTrue(wrapper.is_file())
        self.env["FAKE_BOOTSTRAP_STATUS"] = "31"
        assert BASH is not None
        result = subprocess.run([BASH, wrapper.as_posix()], env=self.env,
                                capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 31, result.stdout + result.stderr)
        launches = [c for c in self.calls("python3") if "--foreground" in c]
        self.assertEqual(len(launches), 1)
        self.assertIn("--no-browser", launches[0])
        self.assertIn("--skip-agent-install", launches[0])
        self.assertIn("127.0.0.1", launches[0])
        self.assertIn("8787", launches[0])
        self.assertTrue(directory.is_dir())
    def test_dry_run_all_missing_components_has_no_side_effects(self):
        for os_name in ("Linux", "Darwin"):
            with self.subTest(os=os_name):
                self.env["FAKE_OS"] = os_name
                before = sorted(p.relative_to(self.home).as_posix() for p in self.home.rglob("*"))
                self.assert_success(self.run_installer("--dry-run"))
                after = sorted(p.relative_to(self.home).as_posix() for p in self.home.rglob("*"))
                self.assertEqual(after, before)
                self.assertFalse(self.calls("curl"))
                self.assertFalse(self.calls("git"))
                self.assertFalse(self.calls("brew"))
                self.assertFalse(self.calls("systemctl"))
                self.assertFalse(self.calls("launchctl"))

    def test_only_rejects_unknown_or_empty_component_before_side_effects(self):
        for selection in ("hermes,unknown", "", "hermes,", ",hermes", "all,webui"):
            with self.subTest(selection=selection):
                result = self.run_installer("--only", selection)
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn("--only", result.stderr)
                self.assertFalse(list(self.home.iterdir()))
                self.assertFalse(self.calls())


if __name__ == "__main__":
    unittest.main()
