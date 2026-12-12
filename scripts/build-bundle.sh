#!/usr/bin/env bash
# Default Exporter: Auto-harvests a champion's working local Antigravity setup
# (CLI + Desktop GUI + gcloud + non-secret WIF configs — strictly stripping all
# OAuth tokens/secrets) into a 100% offline-ready .zip bundle for a global
# shared network folder.
#
# Single required input:
#   --shared-path <REMOTE_SHARED_PATH>   (or SHARED_PATH=<REMOTE_SHARED_PATH>)
#   The remote/global shared network folder where the admin will unzip the .zip
#   (e.g. /vols/tools/antigravity). This script ONLY builds the .zip — it never
#   writes directly to SHARED_PATH.
#
# What happens when an end user runs agy.sh:
#   - ZERO external downloads occur (only WIF SSO authentication reaches out).
#   - ZERO binaries are copied locally; ~/.local/bin/{agy,antigravity,gcloud}
#     are symlinks pointing into SHARED_PATH so every user automatically gets
#     the latest binaries when the shared folder is updated.
#   - ONLY per-user config files are written locally under $HOME.
#
# Usage:
#   ./scripts/build-bundle.sh --shared-path /vols/tools/antigravity
#
# Optional Overrides (auto-harvested from your local machine if omitted):
#   WIF_PROVIDER            locations/<loc>/workforcePools/<pool>/providers/<provider>
#   GCP_QUOTA_PROJECT       Default GCP project ID
#   AGY_CLI_SRC             Local agy binary path
#   GUI_SRC                 Local unpacked Desktop GUI dir or .tar.gz/.zip
#   GCLOUD_SRC              Local google-cloud-sdk dir or .tar.gz
#   ENABLE_ADC              1 or 0 (auto-detected from ~/.gemini/config/config.json)
#   LICENSE_TYPE            enterprise (default) | paygo (written to configs/admin_settings.json)
#   GCP_LOCATION            global (default) | us | eu (paired with GCP_QUOTA_PROJECT in admin_settings.json)
#   CA_CERT_PATH            Optional corporate PEM CA bundle path for admin_settings.json
#   PROXY_ADDRESS           Optional forward proxy URL for admin_settings.json
# Optional Proxy Configuration (never hardcoded — opt-in via flags or env vars):
#   --use-proxy             Harvest current shell http_proxy/https_proxy/no_proxy into bundle defaults
#   --http-proxy <URL>      HTTP proxy URL (e.g. http://proxy.corp.example.com:3128)
#   --https-proxy <URL>     HTTPS proxy URL (defaults to --http-proxy if omitted)
#   --no-proxy <LIST>       Comma-separated no_proxy list (127.0.0.1,localhost,::1 auto-included)
#   --gcp-location <LOC>    global (default) | us | eu (for admin_settings.json)
#   OUT_DIR                 Output directory for .zip (default: <skill>/dist)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ASSETS_DIR="${ASSETS_DIR:-$ROOT_DIR/assets}"
CONFIGS_DIR="${CONFIGS_DIR:-$ASSETS_DIR/configs}"

SHARED_PATH="${SHARED_PATH:-}"
WIF_PROVIDER="${WIF_PROVIDER:-}"
GCP_QUOTA_PROJECT="${GCP_QUOTA_PROJECT:-}"
GCP_LOCATION="${GCP_LOCATION:-global}"
LICENSE_TYPE="${LICENSE_TYPE:-enterprise}"
CA_CERT_PATH="${CA_CERT_PATH:-}"
PROXY_ADDRESS="${PROXY_ADDRESS:-}"
USE_PROXY="${USE_PROXY:-0}"
BUNDLE_HTTP_PROXY="${BUNDLE_HTTP_PROXY:-}"
BUNDLE_HTTPS_PROXY="${BUNDLE_HTTPS_PROXY:-}"
BUNDLE_NO_PROXY="${BUNDLE_NO_PROXY:-}"
BUNDLE_AGY_BINARY="${BUNDLE_AGY_BINARY:-1}"
AGY_CLI_SRC="${AGY_CLI_SRC:-}"
BUNDLE_GUI="${BUNDLE_GUI:-1}"
GUI_SRC="${GUI_SRC:-}"
GUI_URL="${GUI_URL:-}"
BUNDLE_GCLOUD="${BUNDLE_GCLOUD:-1}"
GCLOUD_SRC="${GCLOUD_SRC:-}"
ENABLE_ADC="${ENABLE_ADC:-}"
MANIFEST_BASE_URL="https://antigravity-cli-auto-updater-974169037036.us-central1.run.app"
HUB_UPDATER_BASE_URL="https://antigravity-hub-auto-updater-974169037036.us-central1.run.app"
HUB_GCS_BASE_URL="https://storage.googleapis.com/antigravity-public/antigravity-hub"
PRUNE_BUNDLE="${PRUNE_BUNDLE:-1}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --shared-path)  SHARED_PATH="$2"; shift 2 ;;
    --out-dir)      OUT_DIR="$2"; shift 2 ;;
    --gcp-location) GCP_LOCATION="$2"; shift 2 ;;
    --use-proxy)    USE_PROXY="1"; shift ;;
    --http-proxy)   BUNDLE_HTTP_PROXY="$2"; shift 2 ;;
    --https-proxy)  BUNDLE_HTTPS_PROXY="$2"; shift 2 ;;
    --no-proxy)     BUNDLE_NO_PROXY="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: $0 --shared-path <REMOTE_SHARED_PATH> [--out-dir <DIR>] [--gcp-location global|us|eu] [--use-proxy] [--http-proxy <URL>] [--https-proxy <URL>] [--no-proxy <LIST>]"
      exit 0
      ;;
    *)
      echo "[ERROR] Unknown argument: $1 (use --shared-path <REMOTE_SHARED_PATH>)" >&2
      exit 1
      ;;
  esac
done

# Optional proxy capture (never hardcoded; only populated if user opted in via flags/env)
if [ "$USE_PROXY" = "1" ]; then
  [ -z "$BUNDLE_HTTP_PROXY" ]  && BUNDLE_HTTP_PROXY="${http_proxy:-${HTTP_PROXY:-}}"
  [ -z "$BUNDLE_HTTPS_PROXY" ] && BUNDLE_HTTPS_PROXY="${https_proxy:-${HTTPS_PROXY:-}}"
  [ -z "$BUNDLE_NO_PROXY" ]    && BUNDLE_NO_PROXY="${no_proxy:-${NO_PROXY:-}}"
fi
if [ -n "$BUNDLE_HTTP_PROXY" ] && [ -z "$BUNDLE_HTTPS_PROXY" ]; then
  BUNDLE_HTTPS_PROXY="$BUNDLE_HTTP_PROXY"
fi
if [ -n "$BUNDLE_HTTPS_PROXY" ] && [ -z "$BUNDLE_HTTP_PROXY" ]; then
  BUNDLE_HTTP_PROXY="$BUNDLE_HTTPS_PROXY"
fi
if [ -n "$BUNDLE_HTTP_PROXY" ] || [ -n "$BUNDLE_HTTPS_PROXY" ]; then
  for loopback in "127.0.0.1" "localhost" "::1"; do
    case ",${BUNDLE_NO_PROXY}," in
      *",${loopback},"*) ;;
      *) BUNDLE_NO_PROXY="${BUNDLE_NO_PROXY:+${BUNDLE_NO_PROXY},}${loopback}" ;;
    esac
  done
fi

for cmd in curl sha512sum tar sed python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "[ERROR] Missing required tool '$cmd'." >&2
    exit 1
  fi
done

if [ -z "$SHARED_PATH" ] && [ -t 0 ]; then
  read -rp "Enter the global shared network path where binaries will live (e.g. /vols/tools/antigravity): " SHARED_PATH
fi
if [ -z "$SHARED_PATH" ]; then
  echo "[ERROR] --shared-path (or SHARED_PATH env var) is required." >&2
  echo "        Example: $0 --shared-path /vols/tools/antigravity" >&2
  exit 1
fi
SHARED_PATH="${SHARED_PATH%/}"

if [ -n "${TARGET_ARCH:-}" ]; then
  arch="$TARGET_ARCH"
else
  case "$(uname -m)" in
    x86_64|amd64)  arch="amd64" ;;
    aarch64|arm64) arch="arm64" ;;
    *) echo "[ERROR] Unsupported architecture: $(uname -m) (set TARGET_ARCH=amd64 or arm64)" >&2; exit 1 ;;
  esac
fi

case "$arch" in
  amd64) gcloud_arch="x86_64"; gui_arch="x64" ;;
  arm64) gcloud_arch="arm";    gui_arch="arm64" ;;
  *) echo "[ERROR] Unsupported TARGET_ARCH: $arch (expected amd64 or arm64)" >&2; exit 1 ;;
esac

# --- Step 0: Auto-harvest WIF_PROVIDER, GCP_QUOTA_PROJECT, and ENABLE_ADC from local setup ---
# Strictly reads ONLY non-secret metadata (never copies access/refresh tokens).
eval "$(python3 - "$WIF_PROVIDER" "$GCP_QUOTA_PROJECT" "$ENABLE_ADC" << 'EOF_HARVEST'
import json, os, re, shlex, subprocess, sys

wif_provider = sys.argv[1].strip()
project_id = sys.argv[2].strip()
enable_adc = sys.argv[3].strip()
home = os.path.expanduser("~")

def read_json(path):
  if not path or not os.path.isfile(path):
    return {}
  try:
    with open(path, "r", encoding="utf-8") as f:
      data = json.load(f)
    return data if isinstance(data, dict) else {}
  except (OSError, ValueError):
    return {}

def normalize_wif(val):
  if not isinstance(val, str):
    return ""
  val = re.sub(r"^//iam\.googleapis\.com/", "", val.strip()).lstrip("/")
  if re.match(r"^locations/[^/]+/workforcePools/[^/]+/providers/[^/]+$", val):
    return val
  return ""

# 1. Harvest WIF_PROVIDER from local GUI/CLI token hints or WIF login config (metadata only)
if not wif_provider:
  for p in (
      os.path.join(home, ".gemini", "jetski-standalone-oauth-token"),
      os.path.join(home, ".gemini", "antigravity-cli", "antigravity-oauth-token"),
  ):
    d = read_json(p)
    cand = normalize_wif(d.get("saved_wif_provider") or d.get("wif_provider") or "")
    if cand:
      wif_provider = cand
      break

if not wif_provider:
  login_candidates = [
      os.environ.get("CLOUDSDK_AUTH_LOGIN_CONFIG_FILE", ""),
      os.path.join(home, ".config", "antigravity", "wif-login-config.json"),
      os.path.join(home, ".config", "gcloud", "wif-login-config.json"),
  ]
  for p in login_candidates:
    d = read_json(p)
    cand = normalize_wif(d.get("audience") or "")
    if cand:
      wif_provider = cand
      break

# 2. Harvest GCP_QUOTA_PROJECT from local CLI settings, ADC file, or gcloud config
if not project_id:
  s = read_json(os.path.join(home, ".gemini", "antigravity-cli", "settings.json"))
  gcp = s.get("gcp") if isinstance(s.get("gcp"), dict) else {}
  if isinstance(gcp.get("project"), str) and gcp.get("project").strip():
    project_id = gcp["project"].strip()

if not project_id:
  adc = read_json(os.path.join(home, ".config", "gcloud", "application_default_credentials.json"))
  if isinstance(adc.get("quota_project_id"), str) and adc.get("quota_project_id").strip():
    project_id = adc["quota_project_id"].strip()

if not project_id:
  try:
    out = subprocess.check_output(
        ["gcloud", "config", "get-value", "project"],
        stderr=subprocess.DEVNULL,
        text=True,
    ).strip()
    if out and out != "(unset)":
      project_id = out
  except (OSError, subprocess.SubprocessError):
    pass

# 3. Harvest ENABLE_ADC from ~/.gemini/config/config.json (default: 1)
if not enable_adc:
  c = read_json(os.path.join(home, ".gemini", "config", "config.json"))
  us = c.get("userSettings") if isinstance(c.get("userSettings"), dict) else {}
  if isinstance(us.get("enableAdc"), bool):
    enable_adc = "1" if us["enableAdc"] else "0"
  else:
    enable_adc = "1"

print(f"WIF_PROVIDER={shlex.quote(wif_provider)}")
print(f"GCP_QUOTA_PROJECT={shlex.quote(project_id)}")
print(f"ENABLE_ADC={shlex.quote(enable_adc)}")
EOF_HARVEST
)"

if [ -z "$WIF_PROVIDER" ]; then
  echo "[ERROR] Could not auto-detect WIF_PROVIDER from your local Antigravity/gcloud setup." >&2
  echo "        Sign in with WIF once first, or pass WIF_PROVIDER='locations/global/workforcePools/<pool>/providers/<provider>'." >&2
  exit 1
fi

echo "[INFO] Shared target path: $SHARED_PATH"
echo "[INFO] Harvested WIF_PROVIDER: $WIF_PROVIDER"
echo "[INFO] Harvested GCP_QUOTA_PROJECT: ${GCP_QUOTA_PROJECT:-<none>}"
echo "[INFO] Harvested ENABLE_ADC: $ENABLE_ADC"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

BUNDLE_NAME="antigravity-enterprise-bundle-linux-${arch}"
BUNDLE_ROOT="$WORK_DIR/$BUNDLE_NAME"
mkdir -p "$BUNDLE_ROOT/bin" "$BUNDLE_ROOT/configs"

# --- Step 1: Harvest & sanitize local non-secret configuration files (always WIF) ---
python3 - "$WIF_PROVIDER" "$GCP_QUOTA_PROJECT" "$ENABLE_ADC" "$CONFIGS_DIR" "$BUNDLE_ROOT/configs" << 'EOF_STAGE_CFG'
import json, os, re, sys

provider = re.sub(r"^//iam\.googleapis\.com/", "", sys.argv[1].strip()).lstrip("/")
project_id = sys.argv[2].strip()
enable_adc = sys.argv[3].strip() == "1"
tpl_dir = sys.argv[4]
out_dir = sys.argv[5]
home = os.path.expanduser("~")

if not re.match(r"^locations/[^/]+/workforcePools/[^/]+/providers/[^/]+$", provider):
  raise SystemExit(
      f"[ERROR] WIF_PROVIDER must match 'locations/<loc>/workforcePools/<pool>/providers/<provider>', got: {provider}"
  )

SECRET_KEYS = {
    "access_token", "refresh_token", "id_token", "client_secret",
    "token", "api_key", "apiKey", "password", "secret", "private_key",
}

def sanitize(obj):
  if isinstance(obj, dict):
    return {k: sanitize(v) for k, v in obj.items() if k not in SECRET_KEYS}
  if isinstance(obj, list):
    return [sanitize(v) for v in obj]
  return obj

def load_json(path, fallback):
  if path and os.path.isfile(path):
    try:
      with open(path, "r", encoding="utf-8") as f:
        data = json.load(f)
      if isinstance(data, dict):
        return sanitize(data)
    except (OSError, ValueError):
      pass
  return fallback

# 1a. CLI settings.json (harvest local ~/.gemini/antigravity-cli/settings.json if present)
tpl_settings = load_json(os.path.join(tpl_dir, "agy-cli-settings.json"), {})
cli_settings = load_json(os.path.join(home, ".gemini", "antigravity-cli", "settings.json"), tpl_settings)
if project_id:
  cli_settings.setdefault("gcp", {})["project"] = project_id
  cli_settings["gcp"].setdefault("location", "global")
with open(os.path.join(out_dir, "settings.json"), "w", encoding="utf-8") as f:
  json.dump(cli_settings, f, indent=2)
  f.write("\n")

# 1b. saved_wif_provider seed (ONLY saved_wif_provider — zero tokens!)
with open(os.path.join(out_dir, "wif-provider-seed.json"), "w", encoding="utf-8") as f:
  json.dump({"saved_wif_provider": provider}, f, indent=2)
  f.write("\n")

# 1b2. Desktop Hub app_storage.json / client_storage.json seed (pre-opens Enterprise SSO with WIF provider pre-filled, zero sudo!)
with open(os.path.join(out_dir, "client-storage-seed.json"), "w", encoding="utf-8") as f:
  json.dump({
      "agy.onboarding.lastLoginStrategy": "wif",
      "agy.onboarding.lastWifProvider": provider,
      "jetski.onboarding.lastLoginStrategy": "wif",
      "jetski.onboarding.lastWifProvider": provider,
  }, f, indent=2)
  f.write("\n")

# 1c. CLI onboarding seed
with open(os.path.join(out_dir, "onboarding.json"), "w", encoding="utf-8") as f:
  json.dump({"previousAuthMethod": "wif"}, f, indent=2)
  f.write("\n")

# 1d. gcloud Workforce Identity Pool login config
login_cfg = {
    "universe_domain": "googleapis.com",
    "universe_cloud_web_domain": "cloud.google",
    "type": "external_account_authorized_user_login_config",
    "audience": f"//iam.googleapis.com/{provider}",
    "auth_url": "https://auth.cloud.google/authorize",
    "token_url": "https://sts.googleapis.com/v1/oauthtoken",
    "token_info_url": "https://sts.googleapis.com/v1/introspect",
}
with open(os.path.join(out_dir, "wif-login-config.json"), "w", encoding="utf-8") as f:
  json.dump(login_cfg, f, indent=2)
  f.write("\n")

# 1e. ~/.gemini/config/config.json (harvest local non-secret settings)
app_cfg = load_json(os.path.join(home, ".gemini", "config", "config.json"), {})
app_cfg.setdefault("userSettings", {})["enableAdc"] = enable_adc
with open(os.path.join(out_dir, "config.json"), "w", encoding="utf-8") as f:
  json.dump(app_cfg, f, indent=2)
  f.write("\n")

# 1f. ~/.config/Antigravity/User/settings.json (harvest local GUI settings, enforce update disable)
gui_settings = load_json(os.path.join(home, ".config", "Antigravity", "User", "settings.json"), {})
gui_settings["update.mode"] = "none"
gui_settings["update.titleBar"] = False
with open(os.path.join(out_dir, "gui-user-settings.json"), "w", encoding="utf-8") as f:
  json.dump(gui_settings, f, indent=2)
  f.write("\n")
EOF_STAGE_CFG
chmod 0644 "$BUNDLE_ROOT/configs/"*.json

# 1g. Always generate a schema-compliant optional configs/admin_settings.json
#     (deployed only if IT runs `sudo <shared>/agy.sh --system-mdm`; never required for user installs).
#     Leaves agentControls unset so users retain Turbo mode; enforces dependentRequired on gcpProjectId/gcpLocation/licenseType.
python3 - "$WIF_PROVIDER" "$GCP_QUOTA_PROJECT" "$GCP_LOCATION" "$LICENSE_TYPE" "$CA_CERT_PATH" "$PROXY_ADDRESS" "$BUNDLE_ROOT/configs/admin_settings.json" << 'EOF_ADMIN_CFG'
import json, re, sys

provider = re.sub(r"^//iam\.googleapis\.com/", "", sys.argv[1].strip()).lstrip("/")
project_id = sys.argv[2].strip()
gcp_location = sys.argv[3].strip() or "global"
license_type = sys.argv[4].strip() or "enterprise"
ca_cert_path = sys.argv[5].strip()
proxy_address = sys.argv[6].strip()
out_path = sys.argv[7]

if gcp_location not in ("global", "us", "eu"):
  raise SystemExit(f"[ERROR] GCP_LOCATION must be 'global', 'us', or 'eu', got: {gcp_location}")
if license_type not in ("enterprise", "paygo"):
  raise SystemExit(f"[ERROR] LICENSE_TYPE must be 'enterprise' or 'paygo', got: {license_type}")

auth_controls = {
    "disableConsumerLogin": True,
    "wifProvider": provider,
    "licenseType": license_type,
}
if project_id:
  auth_controls["gcpProjectId"] = project_id
  auth_controls["gcpLocation"] = gcp_location

admin_cfg = {
    "authControls": auth_controls,
    "browserControls": {
        "javascriptExecutionPolicy": "request_review",
    },
    "featureControls": {
        "remoteControlEnabled": False,
    },
}
if ca_cert_path:
  admin_cfg["caCertPath"] = ca_cert_path
if proxy_address:
  admin_cfg["proxy"] = {"address": proxy_address}

with open(out_path, "w", encoding="utf-8") as f:
  json.dump(admin_cfg, f, indent=2)
  f.write("\n")
EOF_ADMIN_CFG
chmod 0644 "$BUNDLE_ROOT/configs/admin_settings.json"

# --- Step 2: Fetch LATEST Antigravity CLI binary (fallback to local if offline) ---
is_elf_binary() {
  local f="$1"
  [ -f "$f" ] && [ -x "$f" ] && [ "$(head -c 4 "$f" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "7f454c46" ]
}

agy_ver="config-only"
if [ "$BUNDLE_AGY_BINARY" = "1" ]; then
  if [ -n "$AGY_CLI_SRC" ]; then
    echo "Bundling explicit Antigravity CLI binary from $AGY_CLI_SRC..."
    install -m 0755 "$AGY_CLI_SRC" "$BUNDLE_ROOT/bin/agy-bin"
    agy_ver="local"
  else
    echo "Fetching latest Antigravity CLI manifest for linux_${arch}..."
    if manifest_json="$(curl -fsSL "$MANIFEST_BASE_URL/manifests/linux_${arch}.json" 2>/dev/null)"; then
      agy_ver="$(printf '%s' "$manifest_json" | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
      agy_url="$(printf '%s' "$manifest_json" | sed -n 's/.*"url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
      agy_sha="$(printf '%s' "$manifest_json" | sed -n 's/.*"sha512"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"

      echo "Downloading latest Antigravity CLI v${agy_ver} (${arch})..."
      payload="$WORK_DIR/agy_payload"
      curl -fsSL -o "$payload" "$agy_url"

      actual_sha="$(sha512sum "$payload" | cut -d' ' -f1)"
      if [ "$actual_sha" != "$agy_sha" ]; then
        echo "[ERROR] SHA-512 checksum mismatch! Expected $agy_sha, got $actual_sha" >&2
        exit 1
      fi

      case "$agy_url" in
        *.tar.gz*)
          tar -xzf "$payload" -C "$WORK_DIR" antigravity
          install -m 0755 "$WORK_DIR/antigravity" "$BUNDLE_ROOT/bin/agy-bin"
          ;;
        *)
          install -m 0755 "$payload" "$BUNDLE_ROOT/bin/agy-bin"
          ;;
      esac
    else
      echo "[WARN] Could not reach CLI release manifest; falling back to local agy binary..."
      for cand in "$HOME/.local/bin/agy-bin" "$HOME/.local/bin/agy" "$(command -v agy 2>/dev/null || true)"; do
        [ -n "$cand" ] || continue
        real_cand="$(readlink -f "$cand" 2>/dev/null || echo "$cand")"
        if is_elf_binary "$real_cand"; then
          AGY_CLI_SRC="$real_cand"
          break
        elif [ -x "$(dirname "$real_cand")/agy-bin" ] && is_elf_binary "$(dirname "$real_cand")/agy-bin"; then
          AGY_CLI_SRC="$(dirname "$real_cand")/agy-bin"
          break
        fi
      done
      if [ -z "$AGY_CLI_SRC" ]; then
        echo "[ERROR] Unable to download latest agy CLI and no local agy binary found." >&2
        exit 1
      fi
      install -m 0755 "$AGY_CLI_SRC" "$BUNDLE_ROOT/bin/agy-bin"
      agy_ver="local-fallback"
    fi
  fi

  cat << 'EOF_CLI_WRAP' > "$BUNDLE_ROOT/bin/agy"
#!/usr/bin/env bash
set -euo pipefail
SELF_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
SHARED_ROOT="$(cd "$SELF_DIR/.." && pwd)"
export AGY_CLI_DISABLE_AUTO_UPDATE="true"
if [ -d "$SHARED_ROOT/google-cloud-sdk/bin" ]; then
  export PATH="$SHARED_ROOT/google-cloud-sdk/bin:$PATH"
fi
exec "$SELF_DIR/agy-bin" "$@"
EOF_CLI_WRAP
  chmod 0755 "$BUNDLE_ROOT/bin/agy"
fi

# --- Step 3: Fetch LATEST Antigravity Desktop GUI (fallback to local if offline) ---
gui_bundled="no"
gui_ver="none"
if [ "$BUNDLE_GUI" = "1" ]; then
  if [ -z "$GUI_SRC" ] && [ -z "$GUI_URL" ]; then
    echo "Fetching latest Antigravity Desktop GUI release metadata..."
    if hub_meta="$(curl -fsSL "$HUB_UPDATER_BASE_URL/releases" 2>/dev/null)"; then
      eval "$(python3 - "$hub_meta" << 'EOF_HUB_META'
import json, shlex, sys
try:
  data = json.loads(sys.argv[1])
  latest = data[0] if isinstance(data, list) and data else (data if isinstance(data, dict) else {})
  v = str(latest.get("version", "")).strip()
  eid = str(latest.get("execution_id", "")).strip()
except Exception:
  v, eid = "", ""
print(f"hub_ver={shlex.quote(v)}")
print(f"hub_eid={shlex.quote(eid)}")
EOF_HUB_META
)"
      if [ -n "${hub_ver:-}" ] && [ -n "${hub_eid:-}" ]; then
        GUI_URL="${HUB_GCS_BASE_URL}/${hub_ver}-${hub_eid}/linux-${gui_arch}/Antigravity.tar.gz"
        gui_ver="$hub_ver"
      fi
    fi
  fi

  if [ -z "$GUI_SRC" ] && [ -n "$GUI_URL" ]; then
    echo "Downloading latest Antigravity Desktop GUI (${gui_ver}, linux-${gui_arch})..."
    gui_dl="$WORK_DIR/Antigravity.tar.gz"
    if curl -fsSL -o "$gui_dl" "$GUI_URL"; then
      GUI_SRC="$gui_dl"
    else
      echo "[WARN] Failed to download Desktop GUI from $GUI_URL; checking local fallback..."
    fi
  fi

  if [ -z "$GUI_SRC" ]; then
    gui_cmd="$(command -v antigravity 2>/dev/null || true)"
    gui_cmd_dir=""
    if [ -n "$gui_cmd" ]; then
      gui_cmd_dir="$(dirname "$(readlink -f "$gui_cmd" 2>/dev/null || echo "$gui_cmd")")"
    fi
    for cand_dir in "$gui_cmd_dir" "$HOME/Antigravity-x64" "$HOME/antigravity" "/opt/antigravity"; do
      if [ -n "$cand_dir" ] && [ -x "$cand_dir/antigravity" ] && [ -f "$cand_dir/resources.pak" ]; then
        GUI_SRC="$cand_dir"
        gui_ver="local-fallback"
        break
      fi
    done
  fi

  if [ -n "$GUI_SRC" ]; then
    mkdir -p "$BUNDLE_ROOT/gui"
    if [ -d "$GUI_SRC" ]; then
      echo "Bundling Antigravity Desktop GUI from $GUI_SRC..."
      cp -a "$GUI_SRC/." "$BUNDLE_ROOT/gui/"
      [ "$gui_ver" = "none" ] && gui_ver="local"
    elif [[ "$GUI_SRC" == *.tar.gz ]] || [[ "$GUI_SRC" == *.tgz ]]; then
      echo "Extracting Antigravity Desktop GUI tarball..."
      tar -xzf "$GUI_SRC" -C "$BUNDLE_ROOT/gui" --strip-components=1 2>/dev/null || tar -xzf "$GUI_SRC" -C "$BUNDLE_ROOT/gui"
    elif [[ "$GUI_SRC" == *.zip ]]; then
      echo "Extracting Antigravity Desktop GUI zip..."
      unzip -q "$GUI_SRC" -d "$BUNDLE_ROOT/gui"
    else
      echo "[ERROR] Unsupported GUI_SRC format: $GUI_SRC (expected directory, .tar.gz, or .zip)" >&2
      exit 1
    fi

    # Prune non-essential GUI bloat (keep en-US.pak + all runtime binaries/libs/resources)
    if [ "$PRUNE_BUNDLE" = "1" ]; then
      if [ -d "$BUNDLE_ROOT/gui/locales" ]; then
        find "$BUNDLE_ROOT/gui/locales" -type f -name '*.pak' ! -name 'en-US.pak' -delete 2>/dev/null || true
      fi
      rm -f "$BUNDLE_ROOT/gui/LICENSES.chromium.html" "$BUNDLE_ROOT/gui/LICENSE.electron.txt" 2>/dev/null || true
    fi

    gui_rel_bin=""
    if [ -x "$BUNDLE_ROOT/gui/antigravity" ]; then
      gui_rel_bin="gui/antigravity"
    else
      found_bin="$(find "$BUNDLE_ROOT/gui" -maxdepth 2 -type f -name antigravity -perm -111 | head -n 1 || true)"
      if [ -n "$found_bin" ]; then
        gui_rel_bin="${found_bin#$BUNDLE_ROOT/}"
      fi
    fi

    if [ -z "$gui_rel_bin" ]; then
      echo "[ERROR] Could not find executable 'antigravity' binary inside $GUI_SRC" >&2
      exit 1
    fi

    cat << EOF_GUI_WRAP > "$BUNDLE_ROOT/bin/antigravity"
#!/usr/bin/env bash
set -euo pipefail
SELF_DIR="\$(cd "\$(dirname "\$(readlink -f "\${BASH_SOURCE[0]}")")" && pwd)"
SHARED_ROOT="\$(cd "\$SELF_DIR/.." && pwd)"
export AGY_CLI_DISABLE_AUTO_UPDATE="true"
if [ -d "\$SHARED_ROOT/google-cloud-sdk/bin" ]; then
  export PATH="\$SHARED_ROOT/google-cloud-sdk/bin:\$PATH"
fi
exec "\$SHARED_ROOT/${gui_rel_bin}" "\$@"
EOF_GUI_WRAP
    chmod 0755 "$BUNDLE_ROOT/bin/antigravity"
    gui_bundled="$gui_ver"
  else
    echo "[ERROR] Could not download latest Desktop GUI or find a local copy (pass GUI_SRC=/path/to/Antigravity-x64)." >&2
    exit 1
  fi
fi

# --- Step 4: Fetch LATEST gcloud CLI (fallback to local if offline) & prune bloat ---
gcloud_bundled="no"
if [ "$BUNDLE_GCLOUD" = "1" ]; then
  if [ -n "$GCLOUD_SRC" ]; then
    if [ -d "$GCLOUD_SRC" ]; then
      echo "Bundling explicit gcloud CLI from $GCLOUD_SRC..."
      cp -a "$GCLOUD_SRC" "$BUNDLE_ROOT/google-cloud-sdk"
    else
      echo "Extracting explicit gcloud tarball $GCLOUD_SRC..."
      tar -xzf "$GCLOUD_SRC" -C "$BUNDLE_ROOT"
    fi
  else
    gcloud_tar="google-cloud-cli-linux-${gcloud_arch}.tar.gz"
    gcloud_url="https://dl.google.com/dl/cloudsdk/channels/rapid/downloads/${gcloud_tar}"
    echo "Downloading latest gcloud CLI (${gcloud_arch}) for offline bundle..."
    if curl -fsSL -o "$WORK_DIR/$gcloud_tar" "$gcloud_url"; then
      tar -xzf "$WORK_DIR/$gcloud_tar" -C "$BUNDLE_ROOT"
    else
      echo "[WARN] Failed to download gcloud; checking local fallback..."
      gcloud_cmd="$(command -v gcloud 2>/dev/null || true)"
      if [ -n "$gcloud_cmd" ]; then
        gcloud_real="$(readlink -f "$gcloud_cmd" 2>/dev/null || echo "$gcloud_cmd")"
        gcloud_root="$(cd "$(dirname "$gcloud_real")/.." && pwd)"
        if [ -x "$gcloud_root/bin/gcloud" ] && [ -d "$gcloud_root/lib/googlecloudsdk" ]; then
          cp -a "$gcloud_root" "$BUNDLE_ROOT/google-cloud-sdk"
        fi
      elif [ -x "$HOME/google-cloud-sdk/bin/gcloud" ]; then
        cp -a "$HOME/google-cloud-sdk" "$BUNDLE_ROOT/google-cloud-sdk"
      fi
    fi
  fi

  if [ ! -x "$BUNDLE_ROOT/google-cloud-sdk/bin/gcloud" ]; then
    echo "[ERROR] Bundled gcloud binary not found at $BUNDLE_ROOT/google-cloud-sdk/bin/gcloud" >&2
    exit 1
  fi

  # Prune unnecessary gcloud components (gsutil, bq, anthoscli, docs, pkg metadata, __pycache__)
  # Keeps gcloud CLI + auth/WIF + bundled Python 3 100% functional while cutting ~50% of zip size.
  if [ "$PRUNE_BUNDLE" = "1" ]; then
    rm -rf \
      "$BUNDLE_ROOT/google-cloud-sdk/platform/gsutil" \
      "$BUNDLE_ROOT/google-cloud-sdk/platform/bq" \
      "$BUNDLE_ROOT/google-cloud-sdk/help" \
      "$BUNDLE_ROOT/google-cloud-sdk/deb" \
      "$BUNDLE_ROOT/google-cloud-sdk/rpm" \
      "$BUNDLE_ROOT/google-cloud-sdk/.install" \
      "$BUNDLE_ROOT/google-cloud-sdk/RELEASE_NOTES" \
      "$BUNDLE_ROOT/google-cloud-sdk/LICENSE" \
      "$BUNDLE_ROOT/google-cloud-sdk/bin/gsutil" \
      "$BUNDLE_ROOT/google-cloud-sdk/bin/bq" \
      "$BUNDLE_ROOT/google-cloud-sdk/bin/anthoscli" \
      "$BUNDLE_ROOT/google-cloud-sdk/bin/docker-credential-gcloud" \
      "$BUNDLE_ROOT/google-cloud-sdk/bin/git-credential-gcloud.sh" \
      2>/dev/null || true
    find "$BUNDLE_ROOT/google-cloud-sdk" -type d -name '__pycache__' -exec rm -rf {} + 2>/dev/null || true
    find "$BUNDLE_ROOT/google-cloud-sdk" -type f -name '*.pyc' -delete 2>/dev/null || true
  fi
  gcloud_bundled="yes"
fi

# --- Step 5: Generate standalone agy.sh wired to SHARED_PATH ---
cat << 'EOF_HEADER' > "$BUNDLE_ROOT/agy.sh"
#!/usr/bin/env bash
#
# agy.sh - Shared-Folder Enterprise Installer & WIF Onboarding Script for
# Google Antigravity (CLI + Desktop GUI + gcloud).
#
# Design:
#   - ALL binaries (agy, antigravity GUI, gcloud) live in the global shared
#     network folder (SHARED_PATH). Updating SHARED_PATH updates every user
#     automatically.
#   - ZERO external downloads occur during install; the ONLY external traffic
#     is Workforce Identity Federation (Okta / Ping) browser authentication.
#   - Starts IMMEDIATELY by creating symlinks in ~/.local/bin/{agy,antigravity,gcloud}
#     pointing into SHARED_PATH (so users need zero pre-installed gcloud/agy/python),
#     then writes ONLY per-user config files locally under $HOME.
#   - Updates bash, zsh, and tcsh/csh profiles automatically.
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
EOF_HEADER

printf 'DEFAULT_SHARED_PATH="%s"\n' "$SHARED_PATH" >> "$BUNDLE_ROOT/agy.sh"
printf 'DEFAULT_PROJECT_ID="%s"\n' "$GCP_QUOTA_PROJECT" >> "$BUNDLE_ROOT/agy.sh"
printf 'DEFAULT_WIF_PROVIDER="%s"\n' "$WIF_PROVIDER" >> "$BUNDLE_ROOT/agy.sh"
printf 'DEFAULT_ENABLE_ADC="%s"\n' "$ENABLE_ADC" >> "$BUNDLE_ROOT/agy.sh"
printf 'DEFAULT_HTTP_PROXY="%s"\n' "$BUNDLE_HTTP_PROXY" >> "$BUNDLE_ROOT/agy.sh"
printf 'DEFAULT_HTTPS_PROXY="%s"\n' "$BUNDLE_HTTPS_PROXY" >> "$BUNDLE_ROOT/agy.sh"
printf 'DEFAULT_NO_PROXY="%s"\n' "$BUNDLE_NO_PROXY" >> "$BUNDLE_ROOT/agy.sh"

cat << 'EOF_BODY' >> "$BUNDLE_ROOT/agy.sh"

SHARED_DIR="${SHARED_PATH:-$DEFAULT_SHARED_PATH}"
BIN_DIR="${AGY_BIN_DIR:-$HOME/.local/bin}"
PROJECT_ID="${PROJECT_ID:-$DEFAULT_PROJECT_ID}"
HTTP_PROXY_CFG="$DEFAULT_HTTP_PROXY"
HTTPS_PROXY_CFG="$DEFAULT_HTTPS_PROXY"
NO_PROXY_CFG="$DEFAULT_NO_PROXY"
USE_SHELL_PROXY="0"
DISABLE_PROXY_CFG="0"
INSTALL_COMPONENTS=""
FORCE_CONFIG="0"
SKIP_LOGIN="0"
LAUNCH_MODE=""
SYSTEM_MDM="0"
APP_ARGS=()

show_help() {
  cat <<EOF
Usage: $0 [options] [-- <app_args>...]

Symlinks shared Antigravity binaries (CLI, GUI, gcloud) from the global shared
network folder into your local bin dir, copies ONLY per-user configs to \$HOME,
and runs Workforce Identity Federation (WIF) browser sign-in with zero external
downloads. Prompts interactively to install Both, GUI only, or CLI only.

Options:
  --shared-path <DIR>    Override global shared binary folder (default: $DEFAULT_SHARED_PATH)
  --bin-dir <DIR>        Local symlink directory (default: $BIN_DIR)
  --project <PROJECT_ID> Override target GCP Project ID (default: ${DEFAULT_PROJECT_ID:-<prompt>})
  --both                 Install both CLI and Desktop GUI symlinks (skip prompt)
  --gui-only             Install Desktop GUI symlink only (default; skip prompt)
  --cli-only             Install CLI symlink only (skip prompt)
  --skip-login           Install symlinks and local configs only (skip browser login)
  --force-config         Overwrite existing user settings.json / config.json
  --gui                  Launch Antigravity Desktop GUI after setup (default)
  --cli                  Launch Antigravity CLI (agy) after setup
  --no-launch            Do not auto-launch Antigravity after setup
  --use-proxy            Persist your current shell http_proxy/https_proxy/no_proxy into shell rc
  --http-proxy <URL>     Configure HTTP proxy URL (never hardcoded; also sets HTTPS if omitted)
  --https-proxy <URL>    Configure HTTPS proxy URL
  --no-proxy <LIST>      Comma-separated no_proxy hosts (127.0.0.1,localhost,::1 auto-included)
  --no-proxy-config      Do not write proxy env vars to shell rc even if bundle includes defaults
  --system-mdm           (Requires sudo) Also install /etc/antigravity/admin_settings.json
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --shared-path)     SHARED_DIR="${2%/}"; shift 2 ;;
    --bin-dir)         BIN_DIR="$2"; shift 2 ;;
    --project)         PROJECT_ID="$2"; shift 2 ;;
    --both)            INSTALL_COMPONENTS="both"; shift ;;
    --gui-only)        INSTALL_COMPONENTS="gui"; shift ;;
    --cli-only)        INSTALL_COMPONENTS="cli"; shift ;;
    --skip-login)      SKIP_LOGIN="1"; shift ;;
    --force-config|--force) FORCE_CONFIG="1"; shift ;;
    --gui)             LAUNCH_MODE="gui"; shift ;;
    --cli)             LAUNCH_MODE="cli"; shift ;;
    --no-launch)       LAUNCH_MODE="none"; shift ;;
    --use-proxy)       USE_SHELL_PROXY="1"; shift ;;
    --http-proxy)      HTTP_PROXY_CFG="$2"; shift 2 ;;
    --https-proxy)     HTTPS_PROXY_CFG="$2"; shift 2 ;;
    --no-proxy)        NO_PROXY_CFG="$2"; shift 2 ;;
    --no-proxy-config) DISABLE_PROXY_CFG="1"; shift ;;
    --system-mdm)      SYSTEM_MDM="1"; shift ;;
    -h|--help)         show_help; exit 0 ;;
    --)                shift; APP_ARGS+=("$@"); break ;;
    *)                 echo "[ERROR] Unknown flag: $1" >&2; exit 1 ;;
  esac
done

# Resolve optional proxy settings (never hardcoded; only applied if configured via flags/env)
if [ "$DISABLE_PROXY_CFG" = "1" ]; then
  HTTP_PROXY_CFG=""
  HTTPS_PROXY_CFG=""
  NO_PROXY_CFG=""
else
  if [ "$USE_SHELL_PROXY" = "1" ]; then
    [ -z "$HTTP_PROXY_CFG" ]  && HTTP_PROXY_CFG="${http_proxy:-${HTTP_PROXY:-}}"
    [ -z "$HTTPS_PROXY_CFG" ] && HTTPS_PROXY_CFG="${https_proxy:-${HTTPS_PROXY:-}}"
    [ -z "$NO_PROXY_CFG" ]    && NO_PROXY_CFG="${no_proxy:-${NO_PROXY:-}}"
  fi
  if [ -n "$HTTP_PROXY_CFG" ] && [ -z "$HTTPS_PROXY_CFG" ]; then
    HTTPS_PROXY_CFG="$HTTP_PROXY_CFG"
  fi
  if [ -n "$HTTPS_PROXY_CFG" ] && [ -z "$HTTP_PROXY_CFG" ]; then
    HTTP_PROXY_CFG="$HTTPS_PROXY_CFG"
  fi
  if [ -n "$HTTP_PROXY_CFG" ] || [ -n "$HTTPS_PROXY_CFG" ]; then
    for loopback in "127.0.0.1" "localhost" "::1"; do
      case ",${NO_PROXY_CFG}," in
        *",${loopback},"*) ;;
        *) NO_PROXY_CFG="${NO_PROXY_CFG:+${NO_PROXY_CFG},}${loopback}" ;;
      esac
    done
    export http_proxy="$HTTP_PROXY_CFG"
    export https_proxy="$HTTPS_PROXY_CFG"
    export HTTP_PROXY="$HTTP_PROXY_CFG"
    export HTTPS_PROXY="$HTTPS_PROXY_CFG"
    export no_proxy="$NO_PROXY_CFG"
    export NO_PROXY="$NO_PROXY_CFG"
    echo "[INFO] Corporate proxy enabled for this session (no_proxy includes 127.0.0.1,localhost,::1)."
  fi
fi

# Auto-resolve actual shared binary root (handles flat unzip OR nested bundle subdir OR running from SHARED_DIR)
has_bundle_bins() {
  local d="$1"
  [ -x "$d/google-cloud-sdk/bin/gcloud" ] || [ -x "$d/bin/agy" ] || [ -x "$d/bin/antigravity" ]
}

if ! has_bundle_bins "$SHARED_DIR"; then
  if has_bundle_bins "$SCRIPT_DIR"; then
    SHARED_DIR="$SCRIPT_DIR"
  else
    nested="$(find "$SHARED_DIR" -maxdepth 2 -type d -name 'antigravity-enterprise-bundle-*' 2>/dev/null | head -n 1 || true)"
    if [ -n "$nested" ] && has_bundle_bins "$nested"; then
      SHARED_DIR="$nested"
    fi
  fi
fi

if [ ! -d "$SHARED_DIR" ] || ! has_bundle_bins "$SHARED_DIR"; then
  echo "[ERROR] Shared binaries not found under $SHARED_DIR (checked bin/ and google-cloud-sdk/bin/)." >&2
  echo "        Unzip the bundle into $DEFAULT_SHARED_PATH first, or pass --shared-path <DIR>." >&2
  exit 1
fi

CFG_SOURCE_DIR="$SHARED_DIR/configs"
if [ ! -d "$CFG_SOURCE_DIR" ] && [ -d "$SCRIPT_DIR/configs" ]; then
  CFG_SOURCE_DIR="$SCRIPT_DIR/configs"
fi

# 1. START IMMEDIATELY WITH SYMLINKS TO SHARED BINARIES (gcloud, CLI, GUI)
HAS_CLI="0"
HAS_GUI="0"
HAS_GCLOUD="0"
[ -x "$SHARED_DIR/bin/agy" ] && HAS_CLI="1"
[ -x "$SHARED_DIR/bin/antigravity" ] && HAS_GUI="1"
[ -x "$SHARED_DIR/google-cloud-sdk/bin/gcloud" ] && HAS_GCLOUD="1"

if [ "$SYSTEM_MDM" = "1" ]; then
  if [ "$(id -u)" -ne 0 ]; then
    echo "[ERROR] --system-mdm requires root (run: sudo $0 --system-mdm)." >&2
    exit 1
  fi
  if [ ! -f "$CFG_SOURCE_DIR/admin_settings.json" ]; then
    echo "[ERROR] $CFG_SOURCE_DIR/admin_settings.json is not in this bundle." >&2
    exit 1
  fi
  mkdir -p -m 0755 /etc/antigravity
  install -m 0644 "$CFG_SOURCE_DIR/admin_settings.json" /etc/antigravity/admin_settings.json
  echo "[SUCCESS] Installed /etc/antigravity/admin_settings.json"
  exit 0
fi

mkdir -p "$BIN_DIR"

# Always symlink shared gcloud FIRST so everything downstream uses the remote shared gcloud (and its bundled Python)
if [ "$HAS_GCLOUD" = "1" ]; then
  ln -sfn "$SHARED_DIR/google-cloud-sdk/bin/gcloud" "$BIN_DIR/gcloud"
  echo "[INFO] Symlinked gcloud: $BIN_DIR/gcloud -> $SHARED_DIR/google-cloud-sdk/bin/gcloud"
else
  echo "[WARN] Bundled gcloud not found at $SHARED_DIR/google-cloud-sdk/bin/gcloud; falling back to system PATH."
fi

export PATH="$BIN_DIR:$SHARED_DIR/google-cloud-sdk/bin:$PATH"
export AGY_CLI_DISABLE_AUTO_UPDATE="true"

# Interactive prompt for Desktop GUI (default), Both, or CLI only when both are bundled
if [ -z "$INSTALL_COMPONENTS" ]; then
  if [ "$HAS_CLI" = "1" ] && [ "$HAS_GUI" = "1" ] && [ -t 0 ]; then
    echo ""
    echo "What would you like to install?"
    echo "  1) Desktop GUI (antigravity) [default]"
    echo "  2) Both Desktop GUI (antigravity) and CLI (agy)"
    echo "  3) CLI only (agy)"
    read -rp "Choose [1-3] (default: 1): " choice
    case "${choice:-1}" in
      1|gui|GUI)   INSTALL_COMPONENTS="gui" ;;
      2|both|BOTH) INSTALL_COMPONENTS="both" ;;
      3|cli|CLI)   INSTALL_COMPONENTS="cli" ;;
      *)           echo "[WARN] Unrecognized choice '$choice'; defaulting to Desktop GUI."; INSTALL_COMPONENTS="gui" ;;
    esac
  elif [ "$HAS_GUI" = "1" ]; then
    INSTALL_COMPONENTS="gui"
  else
    INSTALL_COMPONENTS="both"
  fi
fi

INSTALL_CLI="0"
INSTALL_GUI="0"
case "$INSTALL_COMPONENTS" in
  both) INSTALL_CLI="$HAS_CLI"; INSTALL_GUI="$HAS_GUI" ;;
  gui)  INSTALL_GUI="$HAS_GUI" ;;
  cli)  INSTALL_CLI="$HAS_CLI" ;;
esac

if [ "$INSTALL_CLI" = "1" ]; then
  ln -sfn "$SHARED_DIR/bin/agy" "$BIN_DIR/agy"
  echo "[INFO] Symlinked CLI:    $BIN_DIR/agy -> $SHARED_DIR/bin/agy"
fi
if [ "$INSTALL_GUI" = "1" ]; then
  ln -sfn "$SHARED_DIR/bin/antigravity" "$BIN_DIR/antigravity"
  echo "[INFO] Symlinked GUI:    $BIN_DIR/antigravity -> $SHARED_DIR/bin/antigravity"
fi

resolve_python() {
  if [ -x "$SHARED_DIR/google-cloud-sdk/platform/bundledpythonunix/bin/python3" ]; then
    echo "$SHARED_DIR/google-cloud-sdk/platform/bundledpythonunix/bin/python3"
  elif command -v python3 >/dev/null 2>&1; then
    command -v python3
  else
    echo "[ERROR] python3 not found (checked shared gcloud bundled Python and PATH)." >&2
    exit 1
  fi
}

copy_user_cfg() {
  local src="$1"
  local dst="$2"
  mkdir -p -m 0700 "$(dirname "$dst")"
  if [ ! -f "$dst" ] || [ "$FORCE_CONFIG" = "1" ]; then
    install -m 0600 "$src" "$dst"
    echo "[INFO] Installed local config: $dst"
  else
    echo "[INFO] Preserved existing local config: $dst (pass --force-config to overwrite)"
  fi
}

# Never overwrite an existing token file so active sessions stay intact
seed_if_absent() {
  local src="$1"
  local dst="$2"
  mkdir -p -m 0700 "$(dirname "$dst")"
  if [ ! -f "$dst" ]; then
    install -m 0600 "$src" "$dst"
    echo "[INFO] Pre-seeded WIF hint: $dst"
  fi
}

# 2. Seed per-user local configuration files under $HOME (zero binaries copied locally)
mkdir -p -m 0700 \
  "$HOME/.gemini" \
  "$HOME/.gemini/antigravity" \
  "$HOME/.gemini/config" \
  "$HOME/.gemini/antigravity-cli" \
  "$HOME/.gemini/antigravity-cli/cache" \
  "$HOME/.config/antigravity" \
  "$HOME/.config/Antigravity/User"

copy_user_cfg "$CFG_SOURCE_DIR/settings.json" "$HOME/.gemini/antigravity-cli/settings.json"
copy_user_cfg "$CFG_SOURCE_DIR/wif-login-config.json" "$HOME/.config/antigravity/wif-login-config.json"
copy_user_cfg "$CFG_SOURCE_DIR/config.json" "$HOME/.gemini/config/config.json"
if [ -f "$CFG_SOURCE_DIR/gui-user-settings.json" ]; then
  copy_user_cfg "$CFG_SOURCE_DIR/gui-user-settings.json" "$HOME/.config/Antigravity/User/settings.json"
fi

seed_if_absent "$CFG_SOURCE_DIR/onboarding.json" "$HOME/.gemini/antigravity-cli/cache/onboarding.json"
seed_if_absent "$CFG_SOURCE_DIR/wif-provider-seed.json" "$HOME/.gemini/antigravity-cli/antigravity-oauth-token"
seed_if_absent "$CFG_SOURCE_DIR/wif-provider-seed.json" "$HOME/.gemini/jetski-standalone-oauth-token"

PY="$(resolve_python)"

# Merge Desktop Hub app_storage.json (Electron nativeStorage) + client_storage.json so Enterprise SSO opens with WIF provider pre-filled (zero sudo, preserves existing keys)
if [ -f "$CFG_SOURCE_DIR/client-storage-seed.json" ]; then
  for storage_dst in "$HOME/.config/Antigravity/app_storage.json" "$HOME/.gemini/antigravity/client_storage.json"; do
    "$PY" - "$CFG_SOURCE_DIR/client-storage-seed.json" "$storage_dst" << 'EOF_CLIENT_STORAGE'
import json, os, sys
seed_path, dst_path = sys.argv[1], sys.argv[2]
with open(seed_path, "r", encoding="utf-8") as f:
  seed = json.load(f)
existing = {}
if os.path.isfile(dst_path):
  try:
    with open(dst_path, "r", encoding="utf-8") as f:
      data = json.load(f)
    if isinstance(data, dict):
      existing = data
  except (OSError, ValueError):
    pass
changed = False
for k, v in seed.items():
  if not existing.get(k):
    existing[k] = v
    changed = True
if changed or not os.path.isfile(dst_path):
  os.makedirs(os.path.dirname(dst_path), mode=0o700, exist_ok=True)
  with open(dst_path, "w", encoding="utf-8") as f:
    json.dump(existing, f, indent=2)
    f.write("\n")
  os.chmod(dst_path, 0o600)
EOF_CLIENT_STORAGE
    echo "[INFO] Pre-seeded Desktop SSO WIF provider in $storage_dst"
  done
fi

# 3. Update shell profiles (bash, zsh, AND tcsh/csh)
for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
  [ -f "$rc" ] || continue
  if ! grep -q "# >>> google-antigravity-bundle >>>" "$rc" 2>/dev/null; then
    {
      echo ""
      echo "# >>> google-antigravity-bundle >>>"
      printf 'export PATH="%s:$PATH"\n' "$BIN_DIR"
      echo 'export AGY_CLI_DISABLE_AUTO_UPDATE="true"'
      if [ "$DEFAULT_ENABLE_ADC" = "1" ]; then
        echo 'export AGY_ADC_AUTH="${AGY_ADC_AUTH:-true}"'
      fi
      if [ -n "$PROJECT_ID" ]; then
        printf 'export GOOGLE_CLOUD_QUOTA_PROJECT="${GOOGLE_CLOUD_QUOTA_PROJECT:-%s}"\n' "$PROJECT_ID"
      fi
      echo 'export CLOUDSDK_AUTH_LOGIN_CONFIG_FILE="${CLOUDSDK_AUTH_LOGIN_CONFIG_FILE:-$HOME/.config/antigravity/wif-login-config.json}"'
      if [ -n "$HTTP_PROXY_CFG" ] || [ -n "$HTTPS_PROXY_CFG" ]; then
        printf 'export http_proxy="${http_proxy:-%s}"\n' "$HTTP_PROXY_CFG"
        printf 'export https_proxy="${https_proxy:-%s}"\n' "$HTTPS_PROXY_CFG"
        printf 'export HTTP_PROXY="${HTTP_PROXY:-%s}"\n' "$HTTP_PROXY_CFG"
        printf 'export HTTPS_PROXY="${HTTPS_PROXY:-%s}"\n' "$HTTPS_PROXY_CFG"
        printf 'export no_proxy="${no_proxy:-%s}"\n' "$NO_PROXY_CFG"
        printf 'export NO_PROXY="${NO_PROXY:-%s}"\n' "$NO_PROXY_CFG"
      fi
      echo "# <<< google-antigravity-bundle <<<"
    } >> "$rc"
    echo "[INFO] Updated shell profile: $rc"
  fi
done

for cshrc in "$HOME/.tcshrc" "$HOME/.cshrc"; do
  [ -f "$cshrc" ] || continue
  if ! grep -q "# >>> google-antigravity-bundle >>>" "$cshrc" 2>/dev/null; then
    {
      echo ""
      echo "# >>> google-antigravity-bundle >>>"
      printf 'set path = ( "%s" $path )\n' "$BIN_DIR"
      echo 'setenv AGY_CLI_DISABLE_AUTO_UPDATE "true"'
      if [ "$DEFAULT_ENABLE_ADC" = "1" ]; then
        echo 'setenv AGY_ADC_AUTH "true"'
      fi
      if [ -n "$PROJECT_ID" ]; then
        printf 'setenv GOOGLE_CLOUD_QUOTA_PROJECT "%s"\n' "$PROJECT_ID"
      fi
      echo 'setenv CLOUDSDK_AUTH_LOGIN_CONFIG_FILE "$HOME/.config/antigravity/wif-login-config.json"'
      if [ -n "$HTTP_PROXY_CFG" ] || [ -n "$HTTPS_PROXY_CFG" ]; then
        printf 'setenv http_proxy "%s"\n' "$HTTP_PROXY_CFG"
        printf 'setenv https_proxy "%s"\n' "$HTTPS_PROXY_CFG"
        printf 'setenv HTTP_PROXY "%s"\n' "$HTTP_PROXY_CFG"
        printf 'setenv HTTPS_PROXY "%s"\n' "$HTTPS_PROXY_CFG"
        printf 'setenv no_proxy "%s"\n' "$NO_PROXY_CFG"
        printf 'setenv NO_PROXY "%s"\n' "$NO_PROXY_CFG"
      fi
      echo "# <<< google-antigravity-bundle <<<"
    } >> "$cshrc"
    echo "[INFO] Updated tcsh/csh profile: $cshrc"
  fi
done

export PATH="$BIN_DIR:$PATH"
export AGY_CLI_DISABLE_AUTO_UPDATE="true"
export CLOUDSDK_AUTH_LOGIN_CONFIG_FILE="$HOME/.config/antigravity/wif-login-config.json"

# 4. Run Workforce Identity Federation browser login via shared gcloud
if [ "$SKIP_LOGIN" != "1" ]; then
  if ! command -v gcloud >/dev/null 2>&1; then
    echo "[ERROR] gcloud binary not found in $BIN_DIR or PATH." >&2
    exit 1
  fi

  if [ -z "$PROJECT_ID" ] && [ -t 0 ]; then
    read -rp "Enter your target Google Cloud Project ID (optional, press Enter to skip): " PROJECT_ID
  fi

  if [ -n "${http_proxy:-${https_proxy:-${HTTP_PROXY:-${HTTPS_PROXY:-}}}}" ]; then
    if pgrep -x firefox >/dev/null 2>&1 || pgrep -x firefox-bin >/dev/null 2>&1; then
      echo "[WARN] Firefox is already running. If browser sign-in fails with PR_CONNECT_RESET_ERROR,"
      echo "       close all existing Firefox windows first so Firefox inherits your proxy env vars"
      echo "       (or set Firefox Settings -> Network Settings -> Use system proxy settings)."
    fi
  fi

  echo "[INFO] Starting Workforce Identity Federation browser sign-in ($DEFAULT_WIF_PROVIDER)..."
  gcloud_args=(
    auth application-default login
    "--login-config=$HOME/.config/antigravity/wif-login-config.json"
    "--disable-quota-project"
  )
  if [ -n "$PROJECT_ID" ]; then
    gcloud_args+=("--project=$PROJECT_ID")
  fi
  gcloud "${gcloud_args[@]}"

  adc_file="$HOME/.config/gcloud/application_default_credentials.json"
  if [ -n "${CLOUDSDK_CONFIG:-}" ] && [ -f "$CLOUDSDK_CONFIG/application_default_credentials.json" ] && [ "$CLOUDSDK_CONFIG/application_default_credentials.json" != "$adc_file" ]; then
    mkdir -p -m 0700 "$HOME/.config/gcloud"
    cp "$CLOUDSDK_CONFIG/application_default_credentials.json" "$adc_file"
  fi

  if [ -f "$adc_file" ] && [ -n "$PROJECT_ID" ]; then
    "$PY" - "$adc_file" "$PROJECT_ID" << 'EOF_ADC'
import json, os, sys
adc_path, project_id = sys.argv[1], sys.argv[2]
with open(adc_path, "r", encoding="utf-8") as f:
  data = json.load(f)
data["quota_project_id"] = project_id
with open(adc_path, "w", encoding="utf-8") as f:
  json.dump(data, f, indent=2)
  f.write("\n")
os.chmod(adc_path, 0o600)
EOF_ADC
    echo "[INFO] Injected quota_project_id='$PROJECT_ID' into $adc_file"
  fi
fi

# 5. Auto-launch Desktop GUI by default (or CLI if --cli-only / --cli; skip with --no-launch)
if [ "$DEFAULT_ENABLE_ADC" = "1" ]; then
  export AGY_ADC_AUTH="true"
else
  unset AGY_ADC_AUTH || true
fi
unset GOOGLE_APPLICATION_CREDENTIALS || true

if [ -z "$LAUNCH_MODE" ]; then
  if [ "$INSTALL_GUI" = "1" ] && [ -x "$BIN_DIR/antigravity" ]; then
    LAUNCH_MODE="gui"
  elif [ "$INSTALL_CLI" = "1" ] && [ -x "$BIN_DIR/agy" ]; then
    LAUNCH_MODE="cli"
  else
    LAUNCH_MODE="none"
  fi
fi

if [ "$LAUNCH_MODE" = "gui" ]; then
  if [ ! -x "$BIN_DIR/antigravity" ]; then
    echo "[ERROR] Desktop GUI is not bundled in $SHARED_DIR." >&2
    exit 1
  fi
  echo "[INFO] Launching Antigravity Desktop GUI ($BIN_DIR/antigravity)..."
  exec "$BIN_DIR/antigravity" "${APP_ARGS[@]}"
elif [ "$LAUNCH_MODE" = "cli" ]; then
  if [ ! -x "$BIN_DIR/agy" ]; then
    echo "[ERROR] CLI is not bundled in $SHARED_DIR." >&2
    exit 1
  fi
  echo "[INFO] Launching Antigravity CLI ($BIN_DIR/agy)..."
  exec "$BIN_DIR/agy" "${APP_ARGS[@]}"
fi

echo ""
echo "[SUCCESS] Setup complete! Binaries live in $SHARED_DIR and are symlinked in $BIN_DIR."
echo "          Run 'antigravity' for Desktop GUI or 'agy' for CLI."
EOF_BODY
chmod 0755 "$BUNDLE_ROOT/agy.sh"

# --- Step 6: Create FLAT .zip archive so 'unzip bundle.zip -d <SHARED_PATH>' puts agy.sh, bin/, gui/, google-cloud-sdk/ directly in <SHARED_PATH> ---
OUT_DIR="${OUT_DIR:-$ROOT_DIR/dist}"
mkdir -p "$OUT_DIR"
ZIP_PATH="$OUT_DIR/${BUNDLE_NAME}.zip"
rm -f "$ZIP_PATH"

if command -v zip >/dev/null 2>&1; then
  (cd "$BUNDLE_ROOT" && zip -yqr "$ZIP_PATH" .)
else
  python3 - "$BUNDLE_ROOT" "$ZIP_PATH" << 'EOF_PYZIP'
import os, stat, sys, zipfile

root, zip_path = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
  for dirpath, dirnames, filenames in os.walk(root):
    dirnames.sort()
    for fname in sorted(filenames):
      full = os.path.join(dirpath, fname)
      rel = os.path.relpath(full, root)
      st = os.lstat(full)
      zi = zipfile.ZipInfo(rel)
      if stat.S_ISLNK(st.st_mode):
        zi.create_system = 3
        zi.external_attr = (stat.S_IFLNK | 0o777) << 16
        zf.writestr(zi, os.readlink(full))
      else:
        zi.external_attr = (stat.S_IMODE(st.st_mode) | stat.S_IFREG) << 16
        with open(full, "rb") as f:
          zf.writestr(zi, f.read())
EOF_PYZIP
fi

echo "Offline shared-folder ZIP bundle ready (shared=${SHARED_PATH}, agy=${agy_ver}, gui=${gui_bundled}, gcloud=${gcloud_bundled}): $ZIP_PATH"
echo "Admin next step: mkdir -p $SHARED_PATH && unzip -o $ZIP_PATH -d $SHARED_PATH"
echo "Dev next step:   $SHARED_PATH/agy.sh"
