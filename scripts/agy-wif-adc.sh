#!/usr/bin/env bash
#
# agy-wif-adc.sh - Universal zero-copy-paste Workforce Identity Federation (WIF)
# authentication & launcher for Google Antigravity (CLI + Desktop App) on Linux.
#
# Features:
#   - Auto-installs gcloud CLI (zero-sudo user-local tarball) if not installed.
#   - Auto-installs Antigravity CLI (agy) into a custom --agy-dir if missing.
#   - Uses automatic browser redirect (no manual auth-code copy/pasting).
#   - Runs gcloud ADC login with --disable-quota-project to avoid Workforce STS
#     invalid_client errors, then injects quota_project_id directly into ADC so
#     closing and reopening Antigravity continues loading models.
#   - Seeds ~/.gemini/config/config.json (enableAdc: true) and
#     ~/.gemini/antigravity-cli/settings.json (gcp.project).
#   - Defaults AGY_CLI_DISABLE_AUTO_UPDATE="true" for managed/shared installs.
#
set -euo pipefail

# --- Color Helpers ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()    { echo -e "${BLUE}[INFO]${NC} $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $*"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; }

# --- Configuration Defaults (override via flags or env vars) ---
LOGIN_CONFIG="${LOGIN_CONFIG:-$HOME/.config/gcloud/wif-login-config.json}"
WORKFORCE_POOL_ID="${WORKFORCE_POOL_ID:-}"
WORKFORCE_PROVIDER_ID="${WORKFORCE_PROVIDER_ID:-}"
PROJECT_ID="${PROJECT_ID:-}"
AGY_DIR="${AGY_DIR:-$HOME/.local/bin}"
GCLOUD_DIR="${GCLOUD_DIR:-$HOME/google-cloud-sdk}"
GUI_BIN="${GUI_BIN:-antigravity}"
AGY_CLI_DISABLE_AUTO_UPDATE="${AGY_CLI_DISABLE_AUTO_UPDATE:-true}"
SKIP_LOGIN=false
AUTH_ONLY=false
LAUNCH_GUI=false
AGY_ARGS=()

show_help() {
  cat <<EOF
Usage: $0 [options] [-- <agy_args>...]

Universal browser-redirect Workforce Identity Federation (WIF) ADC login and
launcher for Google Antigravity on Linux. Auto-installs gcloud and agy locally
(zero sudo) if missing. Safe to run via 'curl -fsSL <url> | bash -s -- ...'.

Options:
  --pool-id <ID>         Workforce Identity Pool ID (required unless in env/config)
  --provider-id <ID>     Workforce Identity Provider ID (required unless in env/config)
  --project <PROJECT_ID> Target Google Cloud Project ID (required unless in env/gcloud)
  --login-config <FILE>  Path to WIF login config JSON (default: $LOGIN_CONFIG)
  --agy-dir <DIR>        Custom directory for agy CLI binary (default: $AGY_DIR)
  --gcloud-dir <DIR>     Custom directory to install gcloud if missing (default: $GCLOUD_DIR)
  --gui                  Launch the Antigravity Desktop GUI (--disable-updates) instead of CLI
  --gui-bin <PATH>       Path/name of Antigravity GUI binary (default: $GUI_BIN)
  --skip-login           Skip gcloud browser login if ADC already exists
  --auth-only            Authenticate and configure ADC/settings without launching agy
  -h, --help             Show this help message

Environment Variables:
  WORKFORCE_POOL_ID, WORKFORCE_PROVIDER_ID, PROJECT_ID, LOGIN_CONFIG,
  AGY_DIR, GCLOUD_DIR, GUI_BIN, AGY_CLI_DISABLE_AUTO_UPDATE (default: true)
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --pool-id)       WORKFORCE_POOL_ID="$2"; shift 2 ;;
      --provider-id)   WORKFORCE_PROVIDER_ID="$2"; shift 2 ;;
      --project)       PROJECT_ID="$2"; shift 2 ;;
      --login-config)  LOGIN_CONFIG="$2"; shift 2 ;;
      --agy-dir)       AGY_DIR="$2"; shift 2 ;;
      --gcloud-dir)    GCLOUD_DIR="$2"; shift 2 ;;
      --gui)           LAUNCH_GUI=true; shift ;;
      --gui-bin)       GUI_BIN="$2"; LAUNCH_GUI=true; shift 2 ;;
      --skip-login)    SKIP_LOGIN=true; shift ;;
      --auth-only)     AUTH_ONLY=true; shift ;;
      -h|--help)       show_help; exit 0 ;;
      --)              shift; AGY_ARGS+=("$@"); break ;;
      *)               AGY_ARGS+=("$1"); shift ;;
    esac
  done
}

# --- Helper: Resolve a working Python 3 interpreter (system or gcloud bundled) ---
resolve_python() {
  if command -v python3 &>/dev/null; then
    command -v python3
  elif [[ -x "$GCLOUD_DIR/platform/bundledpythonunix/bin/python3" ]]; then
    echo "$GCLOUD_DIR/platform/bundledpythonunix/bin/python3"
  else
    log_error "python3 not found (checked PATH and $GCLOUD_DIR bundled Python)."
    exit 1
  fi
}

# --- Step 1: Ensure gcloud CLI is installed (zero-sudo local install if missing) ---
ensure_gcloud() {
  export PATH="$GCLOUD_DIR/bin:$HOME/google-cloud-sdk/bin:$PATH:/usr/local/bin:/usr/bin"
  if command -v gcloud &>/dev/null; then
    log_info "Using existing gcloud: $(command -v gcloud)"
    return 0
  fi

  log_info "gcloud CLI not found. Installing locally into $GCLOUD_DIR (no sudo required)..."
  local arch tarball_name url tmp_dir parent_dir
  case "$(uname -m)" in
    x86_64|amd64)   arch="x86_64" ;;
    aarch64|arm64)  arch="arm" ;;
    *)
      log_error "Unsupported Linux architecture for gcloud auto-install: $(uname -m)"
      exit 1
      ;;
  esac

  tarball_name="google-cloud-cli-linux-${arch}.tar.gz"
  url="https://dl.google.com/dl/cloudsdk/channels/rapid/downloads/${tarball_name}"
  tmp_dir="$(mktemp -d)"
  trap 'rm -rf "$tmp_dir"' RETURN

  curl -fsSL -o "$tmp_dir/$tarball_name" "$url"
  tar -xzf "$tmp_dir/$tarball_name" -C "$tmp_dir"

  parent_dir="$(dirname "$GCLOUD_DIR")"
  mkdir -p "$parent_dir"
  rm -rf "$GCLOUD_DIR"
  mv "$tmp_dir/google-cloud-sdk" "$GCLOUD_DIR"

  "$GCLOUD_DIR/install.sh" --quiet --usage-reporting=false --path-update=false >/dev/null
  export PATH="$GCLOUD_DIR/bin:$PATH"

  if ! command -v gcloud &>/dev/null; then
    log_error "gcloud installation succeeded, but binary not found at $GCLOUD_DIR/bin/gcloud."
    exit 1
  fi
  log_success "Installed gcloud CLI at $(command -v gcloud)"
}

# --- Step 2: Create or Validate Workforce Identity Pool Login Config ---
setup_login_config() {
  log_info "Step 1: Preparing Workforce Identity Pool login config ($LOGIN_CONFIG)..."

  # Preserve existing pool/provider from LOGIN_CONFIG if already present
  if [[ -f "$LOGIN_CONFIG" ]]; then
    local existing_aud
    existing_aud=$(grep -o '"audience"[[:space:]]*:[[:space:]]*"[^"]*"' "$LOGIN_CONFIG" || true)
    if [[ -z "$WORKFORCE_POOL_ID" && "$existing_aud" =~ workforcePools/([^/]+)/providers/ ]]; then
      WORKFORCE_POOL_ID="${BASH_REMATCH[1]}"
    fi
    if [[ -z "$WORKFORCE_PROVIDER_ID" && "$existing_aud" =~ providers/([^/\"]+) ]]; then
      WORKFORCE_PROVIDER_ID="${BASH_REMATCH[1]}"
    fi
  fi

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

  mkdir -p "$(dirname "$LOGIN_CONFIG")"
  cat > "$LOGIN_CONFIG" <<EOF
{
  "universe_domain": "googleapis.com",
  "universe_cloud_web_domain": "cloud.google",
  "type": "external_account_authorized_user_login_config",
  "audience": "//iam.googleapis.com/locations/global/workforcePools/${WORKFORCE_POOL_ID}/providers/${WORKFORCE_PROVIDER_ID}",
  "auth_url": "https://auth.cloud.google/authorize",
  "token_url": "https://sts.googleapis.com/v1/oauthtoken",
  "token_info_url": "https://sts.googleapis.com/v1/introspect"
}
EOF
  log_success "Login config ready at $LOGIN_CONFIG"
}

# --- Step 3: Browser-Redirect ADC Login + quota_project_id Injection ---
generate_adc() {
  local adc_dir="$HOME/.config/gcloud"
  local adc_file="$adc_dir/application_default_credentials.json"
  mkdir -p "$adc_dir"

  if [[ -z "$PROJECT_ID" ]]; then
    PROJECT_ID=$(gcloud config get-value project 2>/dev/null || true)
    [[ "$PROJECT_ID" == "(unset)" ]] && PROJECT_ID=""
  fi
  if [[ -z "$PROJECT_ID" && -t 0 ]]; then
    read -rp "Enter your target Google Cloud Project ID: " PROJECT_ID
  fi
  if [[ -z "$PROJECT_ID" ]]; then
    log_error "Target Google Cloud Project ID is required (--project or PROJECT_ID)."
    exit 1
  fi

  if [[ "$SKIP_LOGIN" == "true" && -f "$adc_file" ]]; then
    log_info "Skipping gcloud ADC login (--skip-login specified)."
  else
    log_info "Step 2: Opening browser for SSO (redirects back automatically)..."
    gcloud auth application-default login \
      --login-config="$LOGIN_CONFIG" \
      --project="$PROJECT_ID" \
      --disable-quota-project

    if [[ -n "${CLOUDSDK_CONFIG:-}" && -f "$CLOUDSDK_CONFIG/application_default_credentials.json" && "$CLOUDSDK_CONFIG/application_default_credentials.json" != "$adc_file" ]]; then
      cp "$CLOUDSDK_CONFIG/application_default_credentials.json" "$adc_file"
    fi

    if [[ ! -f "$adc_file" ]]; then
      log_error "ADC file was not found at $adc_file after login."
      exit 1
    fi
  fi

  local py
  py="$(resolve_python)"
  log_info "Step 2b: Setting quota_project_id='$PROJECT_ID' in $adc_file..."
  "$py" - "$adc_file" "$PROJECT_ID" << 'EOF'
import json, os, sys
adc_path, project_id = sys.argv[1], sys.argv[2]
with open(adc_path, "r", encoding="utf-8") as f:
    data = json.load(f)
data["quota_project_id"] = project_id
with open(adc_path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.chmod(adc_path, 0o600)
EOF
  log_success "ADC ready with quota_project_id='$PROJECT_ID' at $adc_file"
}

# --- Step 4: Seed Antigravity ADC & Project Settings (Survives Restarts) ---
configure_antigravity() {
  local py
  py="$(resolve_python)"
  log_info "Step 3: Ensuring Antigravity ADC and project settings..."
  mkdir -p "$HOME/.gemini/config" "$HOME/.gemini/antigravity-cli"

  "$py" - "$HOME/.gemini/config/config.json" << 'EOF'
import json, os, sys
p = sys.argv[1]
data = {}
if os.path.isfile(p):
    try:
        with open(p, "r", encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        data = {}
data.setdefault("userSettings", {})["enableAdc"] = True
with open(p, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.chmod(p, 0o600)
EOF

  "$py" - "$HOME/.gemini/antigravity-cli/settings.json" "$PROJECT_ID" << 'EOF'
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
}

# --- Step 5: Ensure agy is Installed (Custom --agy-dir Supported) & Launch ---
launch_agy() {
  unset GOOGLE_APPLICATION_CREDENTIALS || true
  export AGY_ADC_AUTH="true"
  export GOOGLE_CLOUD_PROJECT="$PROJECT_ID"
  export GOOGLE_CLOUD_QUOTA_PROJECT="$PROJECT_ID"
  export AGY_CLI_DISABLE_AUTO_UPDATE="$AGY_CLI_DISABLE_AUTO_UPDATE"

  if [[ "$AUTH_ONLY" == "true" ]]; then
    log_success "Authentication and configuration complete (--auth-only)."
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
    log_info "Step 4: Launching Antigravity GUI ($gui_cmd --disable-updates)..."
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

  log_info "Step 4: Launching Antigravity CLI ($(command -v agy))..."
  if [[ ${#AGY_ARGS[@]} -gt 0 ]]; then
    exec agy "${AGY_ARGS[@]}"
  else
    exec agy
  fi
}

main() {
  parse_args "$@"
  ensure_gcloud
  setup_login_config
  generate_adc
  configure_antigravity
  launch_agy
}

main "$@"
