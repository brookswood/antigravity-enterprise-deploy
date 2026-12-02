#!/usr/bin/env bash
#
# agy-wif.sh - Universal zero-sudo, zero-gcloud native Workforce Identity
# Federation (WIF) setup & launcher for Google Antigravity (CLI + Desktop GUI).
#
# Why native WIF instead of gcloud ADC?
#   - Automatically discovers and binds the user's Gemini Enterprise (GE)
#     subscription (whereas ambient gcloud ADC defaults to Vertex AI PayGo
#     unless root-only /etc/antigravity/admin_settings.json is configured).
#   - Zero sudo and zero gcloud CLI dependency.
#   - Automatic browser redirect to Okta / Ping SSO (no auth-code copy/paste).
#   - Pre-seeds 1-step WIF sign-in for CLI ("Continue with <provider>") and
#     disables ambient ADC + update prompts for Desktop GUI.
#
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()    { echo -e "${BLUE}[INFO]${NC} $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $*"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; }

WORKFORCE_POOL_ID="${WORKFORCE_POOL_ID:-}"
WORKFORCE_PROVIDER_ID="${WORKFORCE_PROVIDER_ID:-}"
WIF_LOCATION="${WIF_LOCATION:-global}"
PROJECT_ID="${PROJECT_ID:-}"
AGY_DIR="${AGY_DIR:-$HOME/.local/bin}"
GUI_BIN="${GUI_BIN:-antigravity}"
AGY_CLI_DISABLE_AUTO_UPDATE="${AGY_CLI_DISABLE_AUTO_UPDATE:-true}"
LAUNCH_GUI=false
SETUP_ONLY=false
AGY_ARGS=()

show_help() {
  cat <<EOF
Usage: $0 [options] [-- <app_args>...]

Universal zero-sudo, zero-gcloud native Workforce Identity Federation (WIF)
setup and launcher for Google Antigravity (CLI or Desktop GUI). Picks up the
user's Gemini Enterprise (GE) subscription automatically via native WIF SSO.

Options:
  --pool-id <ID>         Workforce Identity Pool ID (required unless in env)
  --provider-id <ID>     Workforce Identity Provider ID (required unless in env)
  --wif-location <LOC>   Workforce Pool location (default: $WIF_LOCATION)
  --project <PROJECT_ID> Optional default GCP Project ID for CLI settings
  --agy-dir <DIR>        Custom directory for agy CLI binary (default: $AGY_DIR)
  --gui                  Launch Antigravity Desktop GUI (--disable-updates)
  --gui-bin <PATH>       Custom path to Antigravity GUI binary (implies --gui)
  --setup-only           Configure native WIF settings without launching
  -h, --help             Show this help message

Environment Variables:
  WORKFORCE_POOL_ID, WORKFORCE_PROVIDER_ID, WIF_LOCATION, PROJECT_ID,
  AGY_DIR, GUI_BIN, AGY_CLI_DISABLE_AUTO_UPDATE (default: true)
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --pool-id)       WORKFORCE_POOL_ID="$2"; shift 2 ;;
      --provider-id)   WORKFORCE_PROVIDER_ID="$2"; shift 2 ;;
      --wif-location)  WIF_LOCATION="$2"; shift 2 ;;
      --project)       PROJECT_ID="$2"; shift 2 ;;
      --agy-dir)       AGY_DIR="$2"; shift 2 ;;
      --gui)           LAUNCH_GUI=true; shift ;;
      --gui-bin)       GUI_BIN="$2"; LAUNCH_GUI=true; shift 2 ;;
      --setup-only)    SETUP_ONLY=true; shift ;;
      -h|--help)       show_help; exit 0 ;;
      --)              shift; AGY_ARGS+=("$@"); break ;;
      *)               AGY_ARGS+=("$1"); shift ;;
    esac
  done
}

resolve_wif_provider() {
  if [[ -z "$WORKFORCE_POOL_ID" && -t 0 ]]; then
    read -rp "Enter your Workforce Pool ID: " WORKFORCE_POOL_ID
  fi
  if [[ -z "$WORKFORCE_PROVIDER_ID" && -t 0 ]]; then
    read -rp "Enter your Workforce Provider ID: " WORKFORCE_PROVIDER_ID
  fi
  if [[ -z "$WORKFORCE_POOL_ID" || -z "$WORKFORCE_PROVIDER_ID" ]]; then
    log_error "Both --pool-id (WORKFORCE_POOL_ID) and --provider-id (WORKFORCE_PROVIDER_ID) are required."
    exit 1
  fi
  WIF_PROVIDER="locations/${WIF_LOCATION}/workforcePools/${WORKFORCE_POOL_ID}/providers/${WORKFORCE_PROVIDER_ID}"
}

configure_native_wif() {
  log_info "Configuring native WIF ($WIF_PROVIDER) and disabling PayGo-only ambient ADC..."
  mkdir -p "$HOME/.gemini/config" \
           "$HOME/.gemini/antigravity-cli/cache" \
           "$HOME/.config/Antigravity/User"

  # 1. Disable ambient ADC in ~/.gemini/config/config.json so GUI/CLI use native WIF + GE subscription
  python3 - "$HOME/.gemini/config/config.json" << 'EOF'
import json, os, sys
p = sys.argv[1]
data = {}
if os.path.isfile(p):
    try:
        with open(p, "r", encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        data = {}
data.setdefault("userSettings", {})["enableAdc"] = False
with open(p, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.chmod(p, 0o600)
EOF

  # 2. Pre-seed 1-step WIF fast sign-in for CLI (only seed token file if absent so active sessions stay intact)
  printf '{\n  "previousAuthMethod": "wif"\n}\n' > "$HOME/.gemini/antigravity-cli/cache/onboarding.json"
  chmod 600 "$HOME/.gemini/antigravity-cli/cache/onboarding.json"

  local token_file="$HOME/.gemini/antigravity-cli/antigravity-oauth-token"
  if [[ ! -f "$token_file" ]]; then
    printf '{\n  "saved_wif_provider": "%s"\n}\n' "$WIF_PROVIDER" > "$token_file"
    chmod 600 "$token_file"
  fi

  # 3. Optional CLI project setting
  if [[ -n "$PROJECT_ID" ]]; then
    python3 - "$HOME/.gemini/antigravity-cli/settings.json" "$PROJECT_ID" << 'EOF'
import json, os, sys
p, project_id = sys.argv[1], sys.argv[2]
data = {}
if os.path.isfile(p):
    try:
        with open(p, "r", encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        data = {}
gcp = data.setdefault("gcp", {})
gcp["project"] = project_id
gcp.setdefault("location", "global")
with open(p, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.chmod(p, 0o600)
EOF
  fi

  # 4. Disable GUI update checks & title bar update button in user settings
  python3 - "$HOME/.config/Antigravity/User/settings.json" << 'EOF'
import json, os, sys
p = sys.argv[1]
data = {}
if os.path.isfile(p):
    try:
        with open(p, "r", encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        data = {}
data["update.mode"] = "none"
data["update.titleBar"] = False
with open(p, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
EOF

  log_success "Native WIF configured (enableAdc=false, GE subscription discovery enabled)."
}

launch_app() {
  # Ensure ambient ADC env vars are unset so Antigravity uses native WIF + GE subscription
  unset AGY_ADC_AUTH || true
  unset GOOGLE_APPLICATION_CREDENTIALS || true
  export AGY_CLI_DISABLE_AUTO_UPDATE="$AGY_CLI_DISABLE_AUTO_UPDATE"

  if [[ "$SETUP_ONLY" == "true" ]]; then
    log_success "Setup complete (--setup-only). WIF Provider: $WIF_PROVIDER"
    return 0
  fi

  if [[ "$LAUNCH_GUI" == "true" ]]; then
    local gui_cmd=""
    if [[ -x "$GUI_BIN" ]]; then
      gui_cmd="$GUI_BIN"
    elif command -v "$GUI_BIN" &>/dev/null; then
      gui_cmd="$(command -v "$GUI_BIN")"
    elif [[ -x "$HOME/antigravity/antigravity" ]]; then
      gui_cmd="$HOME/antigravity/antigravity"
    else
      log_error "Antigravity GUI binary '$GUI_BIN' not found. Pass --gui-bin /path/to/antigravity."
      exit 1
    fi
    log_info "If prompted to sign in inside the GUI, choose Workforce Identity Federation and paste:"
    echo "  $WIF_PROVIDER"
    log_info "Launching Antigravity GUI ($gui_cmd --disable-updates)..."
    if [[ ${#AGY_ARGS[@]} -gt 0 ]]; then
      exec "$gui_cmd" --disable-updates "${AGY_ARGS[@]}"
    else
      exec "$gui_cmd" --disable-updates
    fi
  fi

  export PATH="$AGY_DIR:$HOME/.local/bin:$PATH"
  if ! command -v agy &>/dev/null; then
    log_info "agy CLI not found; installing into $AGY_DIR..."
    mkdir -p "$AGY_DIR"
    curl -fsSL https://antigravity.google/cli/install.sh | bash -s -- --dir "$AGY_DIR" --skip-path
  fi

  log_info "Launching Antigravity CLI ($(command -v agy)) — press Enter on 'Continue with $WORKFORCE_PROVIDER_ID'..."
  if [[ ${#AGY_ARGS[@]} -gt 0 ]]; then
    exec agy "${AGY_ARGS[@]}"
  else
    exec agy
  fi
}

main() {
  parse_args "$@"
  resolve_wif_provider
  configure_native_wif
  launch_app
}

main "$@"
