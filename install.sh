#!/usr/bin/env bash
# Hermes Stack installer for Linux, macOS and WSL2.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/airussianboss/hermes-stack/main/install.sh | bash
#   curl -fsSL .../install.sh | bash -s -- --only opencode,hermes
#
# Options:
#   --only LIST    Comma-separated: opencode,hermes,webui,tailscale,handy,all (default: all)
#   --no-start     Configure login autostart, but do not start Hermes or WebUI now
#   --no-autostart Do not configure login autostart
#   --force        Reinstall / update components even if already present
#   --dry-run      Print commands without executing them
#   -y, --yes      Assume yes for package managers (currently the default)
#   -h, --help     Show this help

set -euo pipefail

# Never let a child git process wait for credentials on stdin.
export GIT_TERMINAL_PROMPT=0

REPO_RAW="${STACK_REPO_RAW:-https://raw.githubusercontent.com/airussianboss/hermes-stack/main}"

if [ -t 1 ]; then
  C_RESET='\033[0m'
  C_BOLD='\033[1m'
  C_DIM='\033[2m'
  C_RED='\033[0;31m'
  C_GREEN='\033[0;32m'
  C_YELLOW='\033[0;33m'
  C_BLUE='\033[0;34m'
else
  C_RESET='' C_BOLD='' C_DIM='' C_RED='' C_GREEN='' C_YELLOW='' C_BLUE=''
fi

log()  { printf '%b\n' "${C_BLUE}==>${C_RESET} ${C_BOLD}$*${C_RESET}"; }
ok()   { printf '%b\n' "  ${C_GREEN}OK${C_RESET}   $*"; }
warn() { printf '%b\n' "  ${C_YELLOW}WARN${C_RESET} $*"; }
err()  { printf '%b\n' "  ${C_RED}ERR${C_RESET}  $*" >&2; }
die()  { err "$*"; exit 1; }

usage() {
  # When the script is piped into bash, $0 is just "bash" — and on some Windows
  # setups it is the bash.exe binary. Only read the header if $0 is this text
  # script, otherwise fall back to the built-in help text.
  if [ -f "$0" ] && [ "$(head -c 2 "$0" 2>/dev/null || true)" = "#!" ]; then
    sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
  else
    cat <<'EOF'
Hermes Stack installer for Linux, macOS and WSL2.

Options:
  --only LIST    Comma-separated: opencode,hermes,webui,tailscale,handy,all (default: all)
  --no-start     Configure login autostart, but do not start Hermes or WebUI now
  --no-autostart Do not configure login autostart (existing services are unchanged)
  --force        Reinstall / update components even if already present
  --dry-run      Print commands without executing them
  -y, --yes      Assume yes for package managers
  -h, --help     Show this help
EOF
  fi
}

ONLY="all"
START_WEBUI=1
AUTOSTART=1
FORCE=0
DRY_RUN=0
ASSUME_YES=1

while [ $# -gt 0 ]; do
  case "$1" in
    --only)
      [ $# -ge 2 ] || die "--only requires a value"
      ONLY="$2"
      shift 2
      ;;
    --no-start)
      START_WEBUI=0
      shift
      ;;
    --no-autostart)
      AUTOSTART=0
      shift
      ;;
    --force)
      FORCE=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -y|--yes)
      ASSUME_YES=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $1 (try --help)"
      ;;
  esac
done

case "$ONLY" in
  ''|,*|*,|*,,*) die "Invalid --only list: $ONLY" ;;
esac
IFS=',' read -r -a components <<<"$ONLY"
for component in "${components[@]}"; do
  case "$component" in
    opencode|hermes|webui|tailscale|handy) ;;
    all) [ "$ONLY" = all ] || die "--only all cannot be combined with other components" ;;
    *) die "Unknown --only component: $component" ;;
  esac
done

wants() {
  [ "$ONLY" = "all" ] && return 0
  case ",$ONLY," in
    *",$1,"*) return 0 ;;
    *) return 1 ;;
  esac
}

have() { command -v "$1" >/dev/null 2>&1; }

run() {
  if [ "$DRY_RUN" = "1" ]; then
    printf '  %b[dry-run]%b' "$C_DIM" "$C_RESET"
    printf ' %q' "$@"
    printf '\n'
    return 0
  fi
  "$@"
}

# ---------------------------------------------------------------------------
# Platform detection
# ---------------------------------------------------------------------------
UNAME_S="$(uname -s)"
case "$UNAME_S" in
  Linux*)  OS="linux" ;;
  Darwin*) OS="macos" ;;
  MINGW*|MSYS*|CYGWIN*)
    die "This is Windows. Use PowerShell instead: irm https://raw.githubusercontent.com/airussianboss/hermes-stack/main/install.ps1 | iex"
    ;;
  *) die "Unsupported operating system: $UNAME_S" ;;
esac

ARCH_RAW="$(uname -m)"
case "$ARCH_RAW" in
  x86_64|amd64) ARCH="x64" ;;
  arm64|aarch64) ARCH="arm64" ;;
  *) ARCH="$ARCH_RAW" ;;
esac

IS_WSL=0
if [ -r /proc/version ] && grep -qi microsoft /proc/version 2>/dev/null; then
  IS_WSL=1
fi

SUDO=""
if [ "$(id -u)" -ne 0 ]; then
  if have sudo; then
    SUDO="sudo"
  fi
fi

run_root() {
  if [ -n "$SUDO" ]; then
    run "$SUDO" "$@"
  else
    run "$@"
  fi
}

detect_pm() {
  if have apt-get; then printf 'apt'
  elif have dnf; then printf 'dnf'
  elif have yum; then printf 'yum'
  elif have pacman; then printf 'pacman'
  elif have brew; then printf 'brew'
  else printf 'none'
  fi
}
PM="$(detect_pm)"

# ---------------------------------------------------------------------------
# PATH helpers
# ---------------------------------------------------------------------------
add_path() {
  local dir="$1"
  [ -n "$dir" ] || return 0
  case ":$PATH:" in
    *":$dir:"*) ;;
    *) PATH="$dir:$PATH"; export PATH ;;
  esac
  [ "$DRY_RUN" = "1" ] && return 0

  local line
  line="export PATH=\"$dir:\$PATH\""
  ensure_line "$HOME/.profile" "$line"
  case "${SHELL:-}" in
    */zsh) ensure_line "$HOME/.zshrc" "$line" ;;
    */bash) ensure_line "$HOME/.bashrc" "$line" ;;
    *)
      [ -f "$HOME/.zshrc" ] && ensure_line "$HOME/.zshrc" "$line"
      [ -f "$HOME/.bashrc" ] && ensure_line "$HOME/.bashrc" "$line"
      ;;
  esac
}

ensure_line() {
  local file="$1" line="$2"
  [ -f "$file" ] || touch "$file"
  if ! grep -Fqx "$line" "$file" 2>/dev/null; then
    printf '\n%s\n' "$line" >>"$file"
  fi
}

# ---------------------------------------------------------------------------
# Prerequisites
# ---------------------------------------------------------------------------
ensure_brew() {
  if have brew; then return 0; fi
  log "Homebrew not found, installing Homebrew..."
  run bash -c 'NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
  if [ -x /opt/homebrew/bin/brew ]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  elif [ -x /usr/local/bin/brew ]; then
    eval "$(/usr/local/bin/brew shellenv)"
  fi
  have brew || { err "Homebrew installation failed"; return 1; }
}

install_base() {
  log "Checking base utilities..."
  if [ "$OS" = "macos" ]; then
    ensure_brew || return 1
    if ! have python3; then
      run brew install python || return 1
    fi
    return 0
  fi

  local need=()
  have curl || need+=(curl)
  have git || need+=(git)
  have tar || need+=(tar)
  have python3 || need+=(python3)

  case "$PM" in
    apt)
      # python3-venv is needed by some Python launchers even when python3 exists.
      if ! python3 -m venv --help >/dev/null 2>&1; then
        need+=(python3-venv)
      fi
      if [ "${#need[@]}" -gt 0 ]; then
        run_root env DEBIAN_FRONTEND=noninteractive apt-get update -y
        run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y "${need[@]}" ca-certificates
      fi
      ;;
    dnf)
      [ "${#need[@]}" -gt 0 ] && run_root dnf install -y "${need[@]}" ca-certificates
      ;;
    yum)
      [ "${#need[@]}" -gt 0 ] && run_root yum install -y "${need[@]}" ca-certificates
      ;;
    pacman)
      [ "${#need[@]}" -gt 0 ] && run_root pacman -Sy --noconfirm --needed "${need[@]}" ca-certificates
      ;;
    *)
      if [ "${#need[@]}" -gt 0 ]; then
        err "Missing utilities: ${need[*]}. Install them manually and rerun."
        return 1
      fi
      ;;
  esac
  return 0
}

# ---------------------------------------------------------------------------
# OpenCode
# ---------------------------------------------------------------------------
install_opencode() {
  local bin="$HOME/.opencode/bin/opencode"
  if [ -x "$bin" ] && [ "$FORCE" != "1" ]; then
    ok "OpenCode already installed: $bin"
    add_path "$HOME/.opencode/bin"
    "$bin" --version || return 1
    return 0
  fi

  log "Installing OpenCode v2..."
  run bash -o pipefail -c 'curl -fsSL https://opencode.ai/v2/install | bash' || return 1
  add_path "$HOME/.opencode/bin"
  if [ -x "$bin" ]; then
    ok "OpenCode installed: $bin"
    "$bin" --version || return 1
  elif have opencode; then
    ok "OpenCode installed: $(command -v opencode)"
    opencode --version || return 1
  else
    err "OpenCode binary not found after installation"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Login services (never system services or linger)
# ---------------------------------------------------------------------------
find_hermes() {
  local candidate
  for candidate in "$HOME/.local/bin/hermes" "$HOME/.hermes/bin/hermes"; do
    if [ -x "$candidate" ]; then printf '%s\n' "$candidate"; return 0; fi
  done
  command -v hermes
}

# systemd expands percent specifiers and ExecStart dollar variables even in quotes.
systemd_argument() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//%/%%}"
  value="${value//\$/\$\$}"
  printf '"%s"' "$value"
}

configure_login_service() {
  local name="$1" launcher="$2"
  shift 2
  [ "$AUTOSTART" = "1" ] || return 0
  local data="${XDG_DATA_HOME:-$HOME/.local/share}/hermes-stack"
  local wrapper="$data/$name.sh"
  local config="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
  local start_now="$START_WEBUI"
  if [ "$DRY_RUN" = "1" ]; then
    log "[dry-run] Configure $name login autostart ($OS), start now: $START_WEBUI"
    return 0
  fi
  if [ "$OS" = "linux" ] && [ -e "$config/$name.service" ]; then
    ok "Existing $name service preserved; its settings and startup policy are unchanged"
    return 0
  fi
  if [ "$OS" = "macos" ] && [ -e "$HOME/Library/LaunchAgents/ai.hermes.${name#hermes-}.plist" ]; then
    ok "Existing $name LaunchAgent preserved; its settings and startup policy are unchanged"
    return 0
  fi
  if [ -e "$wrapper" ]; then
    err "Existing launcher without a matching service preserved: $wrapper. Review it before enabling autostart."
    return 1
  fi
  if [ "$OS" = "linux" ]; then
    have systemctl && systemctl --user show-environment >/dev/null 2>&1 || {
    err "A running systemd user manager is required for login autostart. Use --no-autostart to opt out."
    return 1
    }
  fi
  if [ "$name" = hermes-webui ] && [ "$start_now" = "1" ] &&
     curl --noproxy '*' -fsS --max-time 2 http://127.0.0.1:8787/health >/dev/null 2>&1; then
    start_now=0
    ok "WebUI already running; configure next-login startup without launching a second server"
  fi
  mkdir -p "$data" "$config" || return 1
  {
    printf '#!/usr/bin/env bash\nset -euo pipefail\n'
    printf 'export PATH=%q\n' "$(dirname "$launcher"):$HOME/.local/bin:$HOME/.hermes/bin:/usr/local/bin:/usr/bin:/bin"
    printf 'export HERMES_HOME=%q\n' "${HERMES_HOME:-$HOME/.hermes}"
    printf 'cd %q\n' "$HOME"
    if [ "$name" = hermes-webui ]; then
      printf "if curl --noproxy '*' -fsS --max-time 2 http://127.0.0.1:8787/health >/dev/null 2>&1; then exit 0; fi\n"
    fi
    printf 'exec %q' "$launcher"
    printf ' %q' "$@"
    printf '\n'
  } >"$wrapper" || return 1
  chmod 700 "$wrapper" || return 1
  if [ "$OS" = "macos" ]; then
    configure_launch_agent "$name" "$wrapper" "$data" "$start_now"
    return $?
  fi
  {
    printf '[Unit]\nDescription=Hermes Stack %s (login)\n\n[Service]\nType=simple\n' "$name"
    printf 'ExecStart=/bin/bash %s\n' "$(systemd_argument "$wrapper")"
    printf 'Restart=on-failure\nRestartSec=5\n\n[Install]\nWantedBy=default.target\n'
  } >"$config/$name.service" || return 1
  systemctl --user daemon-reload || return 1
  systemctl --user enable "$name.service" || return 1
  systemctl --user is-enabled --quiet "$name.service" || return 1
  if [ "$start_now" = "1" ]; then
    if ! systemctl --user is-active --quiet "$name.service"; then
      systemctl --user start "$name.service" || return 1
    fi
    systemctl --user is-active --quiet "$name.service" || return 1
  fi
  ok "$name login autostart configured"
}

configure_launch_agent() {
  local name="$1" wrapper="$2" data="$3" start_now="${4:-$START_WEBUI}"
  local label="ai.hermes.${name#hermes-}"
  # Match Hermes's standard gateway label so a rerun does not create a sibling.
  [ "$name" != hermes-gateway ] || label=ai.hermes.gateway
  local agents="$HOME/Library/LaunchAgents"
  local plist="$agents/$label.plist"
  mkdir -p "$agents" "$data/logs" || return 1
  python3 - "$plist" "$label" "$wrapper" "$data/logs/$name.log" <<'PY' || return 1
import plistlib, sys
with open(sys.argv[1], "wb") as stream:
    plistlib.dump({
        "Label": sys.argv[2],
        "ProgramArguments": ["/bin/bash", sys.argv[3]],
        "RunAtLoad": True,
        "KeepAlive": {"SuccessfulExit": False},
        "ThrottleInterval": 5,
        "StandardOutPath": sys.argv[4],
        "StandardErrorPath": sys.argv[4],
    }, stream)
PY
  chmod 600 "$plist" || return 1
  if [ "$start_now" = "1" ]; then
    local domain="gui/$(id -u)"
    launchctl enable "$domain/$label" || return 1
    if ! launchctl print "$domain/$label" >/dev/null 2>&1; then
      launchctl bootstrap "$domain" "$plist" || return 1
    fi
    launchctl print "$domain/$label" >/dev/null || return 1
  fi
  ok "$name login LaunchAgent configured"
}

finish_hermes() {
  local launcher
  launcher="$(find_hermes)" || { err "hermes launcher not found"; return 1; }
  "$launcher" --version || return 1
  configure_login_service hermes-gateway "$launcher" gateway run
}

# ---------------------------------------------------------------------------
# Hermes Agent
# ---------------------------------------------------------------------------
install_hermes() {
  if { have hermes || [ -x "$HOME/.local/bin/hermes" ] || [ -x "$HOME/.hermes/bin/hermes" ]; } &&
     [ "$FORCE" != "1" ]; then
    ok "Hermes Agent already installed"
    add_path "$HOME/.local/bin"
    add_path "$HOME/.hermes/bin"
    finish_hermes
    return $?
  fi

  log "Installing Hermes Agent (non-interactive)..."
  run bash -o pipefail -c 'curl -fsSL https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh | bash -s -- --non-interactive' || return 1
  add_path "$HOME/.local/bin"
  add_path "$HOME/.hermes/bin"

  if have hermes || [ -x "$HOME/.local/bin/hermes" ] || [ -x "$HOME/.hermes/bin/hermes" ]; then
    ok "Hermes Agent installed"
  else
    err "hermes command not found after installation"
    return 1
  fi
  finish_hermes
}

# ---------------------------------------------------------------------------
# Hermes WebUI
# ---------------------------------------------------------------------------
install_webui() {
  local dir="${HERMES_WEBUI_DIR:-$HOME/hermes-webui}"

  if [ -d "$dir/.git" ]; then
    ok "WebUI checkout exists: $dir"
    if [ "$FORCE" = "1" ]; then
      GIT_TERMINAL_PROMPT=0 run git -c http.version=HTTP/1.1 -C "$dir" pull --ff-only || warn "git pull failed, using existing checkout"
    fi
  else
    log "Cloning Hermes WebUI to $dir..."
    GIT_TERMINAL_PROMPT=0 run git -c http.version=HTTP/1.1 clone --depth 1 https://github.com/nesquena/hermes-webui.git "$dir" || return 1
  fi

  [ -f "$dir/bootstrap.py" ] || { err "bootstrap.py not found in $dir"; return 1; }
  prepare_webui "$dir" || return 1
  local python
  python="$(command -v python3)" || return 1
  if [ "$AUTOSTART" = "1" ]; then
    configure_login_service hermes-webui "$python" "$dir/bootstrap.py" 8787 \
      --host 127.0.0.1 --foreground --no-browser --skip-agent-install || return 1
  elif [ "$START_WEBUI" = "1" ]; then
    run "$python" "$dir/bootstrap.py" 8787 --host 127.0.0.1 --no-browser --skip-agent-install || return 1
  fi
  ok "WebUI installed; start now: $START_WEBUI; login autostart: $AUTOSTART"
}

prepare_webui() {
  local dir="$1"
  log "Preparing WebUI dependencies without launching a server..."
  # Upstream has no install-only CLI. Reuse its current bootstrap helpers rather
  # than guessing a venv path or starting a temporary/detached server.
  python3 - --prepare-webui "$dir" <<'PY'
import importlib.util, pathlib, sys
root = pathlib.Path(sys.argv[2]).resolve()
sys.path.insert(0, str(root))
spec = importlib.util.spec_from_file_location("bootstrap", root / "bootstrap.py")
bootstrap = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bootstrap)
agent_dir = bootstrap.discover_agent_dir()
if not agent_dir and not bootstrap.hermes_command_exists():
    raise RuntimeError("Hermes Agent is required. Rerun with --only hermes,webui.")
bootstrap.ensure_python_has_webui_deps(bootstrap.discover_launcher_python(agent_dir), agent_dir)
PY
}

# ---------------------------------------------------------------------------
# Tailscale
# ---------------------------------------------------------------------------
install_tailscale() {
  if [ "$OS" = "macos" ]; then
    ensure_brew || return 1
    if [ "$FORCE" != "1" ] && brew list --cask tailscale >/dev/null 2>&1; then
      ok "Tailscale already installed (Homebrew cask)"
      return 0
    fi
    log "Installing Tailscale (Homebrew cask)..."
    run brew install --cask tailscale || return 1
    ok "Tailscale installed"
    return 0
  fi

  if have tailscale && [ "$FORCE" != "1" ]; then
    ok "Tailscale already installed: $(command -v tailscale)"
    return 0
  fi

  log "Installing Tailscale..."
  if [ -z "$SUDO" ] && [ "$(id -u)" -ne 0 ]; then
    err "Tailscale installation needs root (sudo not found). Rerun as root."
    return 1
  fi
  run_root bash -o pipefail -c 'curl -fsSL https://tailscale.com/install.sh | sh' || return 1
  ok "Tailscale installed"
}

# ---------------------------------------------------------------------------
# Handy
# ---------------------------------------------------------------------------
handy_asset_url() {
  local json="$1" pattern="$2"
  printf '%s' "$json" |
    grep -o '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]*"' |
    sed -E 's/.*"([^"]+)"$/\1/' |
    grep -E "$pattern" |
    head -n 1
}

install_handy() {
  if [ "$OS" = "macos" ]; then
    ensure_brew || return 1
    if [ "$FORCE" != "1" ] && brew list --cask handy >/dev/null 2>&1; then
      ok "Handy already installed (Homebrew cask)"
      return 0
    fi
    log "Installing Handy (Homebrew cask)..."
    run brew install --cask handy || return 1
    ok "Handy installed"
    return 0
  fi

  if have handy && [ "$FORCE" != "1" ]; then
    ok "Handy already installed: $(command -v handy)"
    return 0
  fi

  log "Resolving latest Handy release..."
  local json
  json="$(curl -fsSL https://api.github.com/repos/cjpais/handy/releases/latest)" || return 1

  local url=""
  local tmp
  tmp="$(mktemp -d)"

  case "$PM" in
    apt)
      case "$ARCH" in
        x64) url="$(handy_asset_url "$json" '_amd64\.deb$')" ;;
        arm64) url="$(handy_asset_url "$json" '_arm64\.deb$')" ;;
      esac
      [ -n "$url" ] || { rm -rf "$tmp"; err "No Handy .deb for $ARCH"; return 1; }
      log "Installing Handy .deb..."
      curl -fL "$url" -o "$tmp/handy.deb" || { rm -rf "$tmp"; return 1; }
      run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y "$tmp/handy.deb" || { rm -rf "$tmp"; return 1; }
      ;;
    dnf|yum)
      case "$ARCH" in
        x64) url="$(handy_asset_url "$json" 'x86_64\.rpm$')" ;;
        arm64) url="$(handy_asset_url "$json" 'aarch64\.rpm$')" ;;
      esac
      [ -n "$url" ] || { rm -rf "$tmp"; err "No Handy .rpm for $ARCH"; return 1; }
      log "Installing Handy .rpm..."
      curl -fL "$url" -o "$tmp/handy.rpm" || { rm -rf "$tmp"; return 1; }
      run_root "$PM" install -y "$tmp/handy.rpm" || { rm -rf "$tmp"; return 1; }
      ;;
    *)
      case "$ARCH" in
        x64) url="$(handy_asset_url "$json" '_amd64\.AppImage$')" ;;
        arm64) url="$(handy_asset_url "$json" '_aarch64\.AppImage$')" ;;
      esac
      [ -n "$url" ] || { rm -rf "$tmp"; err "No Handy AppImage for $ARCH"; return 1; }
      log "Installing Handy AppImage to ~/.local/bin..."
      mkdir -p "$HOME/.local/bin"
      curl -fL "$url" -o "$HOME/.local/bin/handy.AppImage" || { rm -rf "$tmp"; return 1; }
      chmod +x "$HOME/.local/bin/handy.AppImage"
      ln -sf "$HOME/.local/bin/handy.AppImage" "$HOME/.local/bin/handy"
      add_path "$HOME/.local/bin"
      ;;
  esac

  rm -rf "$tmp"
  ok "Handy installed"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
log "Hermes Stack installer"
printf '    OS: %s/%s' "$OS" "$ARCH"
[ "$IS_WSL" = "1" ] && printf ' (WSL)'
printf '\n    Components: %s\n\n' "$ONLY"

if [ "$DRY_RUN" = "1" ]; then
  log "[dry-run] No files, downloads, packages, or services will be changed."
  wants opencode && log "[dry-run] Install/reuse OpenCode via https://opencode.ai/v2/install; verify opencode --version"
  wants hermes && log "[dry-run] Install/reuse official Hermes launcher; verify hermes --version"
  wants webui && log "[dry-run] Clone/update nesquena/hermes-webui; prepare bootstrap dependencies (no temporary server)"
  wants tailscale && log "[dry-run] Install/reuse Tailscale"
  wants handy && log "[dry-run] Resolve and install/reuse Handy release"
  if [ "$AUTOSTART" = "1" ]; then
    wants hermes && log "[dry-run] Configure $OS login service for Hermes gateway; start now: $START_WEBUI"
    wants webui && log "[dry-run] Configure $OS login service for foreground WebUI on 127.0.0.1:8787; start now: $START_WEBUI"
  else
    log "[dry-run] Login autostart disabled; existing services unchanged"
  fi
  exit 0
fi

install_base || die "Could not prepare base utilities"

RESULTS=()
FAILED=0
run_component() {
  local name="$1"
  shift
  printf '\n'
  log "$name"
  if ( set -e; "$@" ); then
    RESULTS+=("OK   $name")
  else
    RESULTS+=("FAIL $name")
    FAILED=$((FAILED + 1))
  fi
}

if wants opencode;  then run_component "OpenCode"  install_opencode;  fi
if wants hermes;    then run_component "Hermes Agent" install_hermes; fi
if wants webui;     then run_component "Hermes WebUI" install_webui; fi
if wants tailscale; then run_component "Tailscale" install_tailscale; fi
if wants handy;     then run_component "Handy"     install_handy; fi

add_path "$HOME/.opencode/bin"
add_path "$HOME/.local/bin"
add_path "$HOME/.hermes/bin"

printf '\n%b\n' "${C_BOLD}===== Summary =====${C_RESET}"
for item in "${RESULTS[@]}"; do
  case "$item" in
    OK*)   printf '  %b%s%b\n' "$C_GREEN" "$item" "$C_RESET" ;;
    FAIL*) printf '  %b%s%b\n' "$C_RED" "$item" "$C_RESET" ;;
    *)     printf '  %s\n' "$item" ;;
  esac
done

cat <<'EOF'

Next steps:
  hermes setup      # choose a provider/model and finish Hermes onboarding
  tailscale up      # log in to Tailscale
  opencode          # start OpenCode
  WebUI             # http://127.0.0.1:8787

Open a new terminal (or source your shell rc file) so PATH changes apply.
EOF

if [ "$FAILED" -gt 0 ]; then
  printf '\n%bSome components failed. See the summary above.%b\n' "$C_YELLOW" "$C_RESET" >&2
  exit 1
fi
