#!/usr/bin/env bash
# Default Exporter: Builds a 100% offline-ready portable .zip bundle for a
# global shared network folder (e.g. /vols/tools/antigravity or /opt/antigravity).
#
# Everything needed at install time is packed into the .zip at build time:
#   - bin/agy-bin                   (SHA-512 verified Antigravity CLI binary)
#   - bin/agy                       (thin shared wrapper -> execs shared agy-bin)
#   - gui/                          (optional unpacked Antigravity Desktop GUI)
#   - bin/antigravity               (thin shared wrapper -> execs shared gui/antigravity)
#   - google-cloud-sdk/             (bundled gcloud CLI for WIF browser login; zero sudo)
#   - configs/*                     (WIF login config, saved_wif_provider seed, settings)
#   - agy.sh                        (per-user installer: keeps ALL binaries in the shared
#                                    folder, symlinks ~/.local/bin/{agy,antigravity,gcloud}
#                                    into the shared folder, seeds local ~/.gemini configs,
#                                    updates bash/zsh/tcsh profiles, and runs WIF SSO login)
#
# At user install time, ZERO external downloads occur — the ONLY external
# network call is Workforce Identity Federation (Okta / Ping) authentication.
#
# Usage:
#   WIF_PROVIDER="locations/global/workforcePools/example-pool/providers/example-okta" \
#   GCP_QUOTA_PROJECT="example-gcp-project" \
#   GUI_SRC="/path/to/Antigravity-x64" \
#     ./scripts/build-bundle.sh
#
# Optional Build-Time Variables:
#   WIF_PROVIDER            (Required) locations/<loc>/workforcePools/<pool>/providers/<provider>
#   GCP_QUOTA_PROJECT       Default GCP project ID written to settings & injected into ADC
#   TARGET_ARCH             amd64 | arm64 (default: host arch)
#   BUNDLE_AGY_BINARY       1 (default) to bundle CLI binary; 0 for config-only test
#   AGY_CLI_SRC             Optional local path to an already-downloaded agy binary
#   BUNDLE_GUI              1 (default) to bundle Desktop GUI if GUI_SRC/GUI_URL provided; 0 to skip
#   GUI_SRC                 Local unpacked GUI dir (e.g. Antigravity-x64/) or .tar.gz/.zip archive
#   GUI_URL                 Optional URL to fetch Linux GUI archive at build time
#   BUNDLE_GCLOUD           1 (default) to bundle gcloud CLI into shared folder; 0 to skip
#   GCLOUD_SRC              Optional local google-cloud-sdk/ dir or .tar.gz archive
#   ENABLE_ADC              1 (default) to enable ADC in ~/.gemini/config/config.json; 0 for native WIF
#   INCLUDE_ADMIN_SETTINGS  1 to include optional /etc/antigravity/admin_settings.json
#   OUT_DIR                 Output directory for the .zip (default: <skill>/dist)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ASSETS_DIR="${ASSETS_DIR:-$ROOT_DIR/assets}"
CONFIGS_DIR="${CONFIGS_DIR:-$ASSETS_DIR/configs}"

WIF_PROVIDER="${WIF_PROVIDER:-}"
GCP_QUOTA_PROJECT="${GCP_QUOTA_PROJECT:-}"
BUNDLE_AGY_BINARY="${BUNDLE_AGY_BINARY:-1}"
AGY_CLI_SRC="${AGY_CLI_SRC:-}"
BUNDLE_GUI="${BUNDLE_GUI:-1}"
GUI_SRC="${GUI_SRC:-}"
GUI_URL="${GUI_URL:-}"
BUNDLE_GCLOUD="${BUNDLE_GCLOUD:-1}"
GCLOUD_SRC="${GCLOUD_SRC:-}"
ENABLE_ADC="${ENABLE_ADC:-1}"
INCLUDE_ADMIN_SETTINGS="${INCLUDE_ADMIN_SETTINGS:-0}"
MANIFEST_BASE_URL="https://antigravity-cli-auto-updater-974169037036.us-central1.run.app"

for cmd in curl sha512sum tar sed python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "[ERROR] Missing required tool '$cmd'." >&2
    exit 1
  fi
done

if [ -z "$WIF_PROVIDER" ]; then
  echo "[ERROR] WIF_PROVIDER is required (this bundle always uses Workforce Identity Federation)." >&2
  echo "        Example: WIF_PROVIDER='locations/global/workforcePools/example-pool/providers/example-okta' $0" >&2
  exit 1
fi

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
  amd64) gcloud_arch="x86_64" ;;
  arm64) gcloud_arch="arm" ;;
  *) echo "[ERROR] Unsupported TARGET_ARCH: $arch (expected amd64 or arm64)" >&2; exit 1 ;;
esac

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

BUNDLE_NAME="antigravity-enterprise-bundle-linux-${arch}"
BUNDLE_ROOT="$WORK_DIR/$BUNDLE_NAME"
mkdir -p "$BUNDLE_ROOT/bin" "$BUNDLE_ROOT/configs"

# 1. Stage JSON configuration files (always WIF)
install -m 0644 "$CONFIGS_DIR/agy-cli-settings.json" "$BUNDLE_ROOT/configs/settings.json"

python3 - "$WIF_PROVIDER" "$GCP_QUOTA_PROJECT" "$ENABLE_ADC" "$BUNDLE_ROOT/configs" << 'EOF_WIF'
import json, os, re, sys

provider = re.sub(r"^//iam\.googleapis\.com/", "", sys.argv[1].strip()).lstrip("/")
project_id = sys.argv[2].strip()
enable_adc = sys.argv[3].strip() == "1"
cfg_dir = sys.argv[4]

if not re.match(r"^locations/[^/]+/workforcePools/[^/]+/providers/[^/]+$", provider):
  raise SystemExit(
      f"[ERROR] WIF_PROVIDER must match 'locations/<loc>/workforcePools/<pool>/providers/<provider>', got: {provider}"
  )

# 1a. saved_wif_provider seed (used by BOTH CLI and Desktop GUI)
with open(os.path.join(cfg_dir, "wif-provider-seed.json"), "w", encoding="utf-8") as f:
  json.dump({"saved_wif_provider": provider}, f, indent=2)
  f.write("\n")

# 1b. CLI onboarding seed
with open(os.path.join(cfg_dir, "onboarding.json"), "w", encoding="utf-8") as f:
  json.dump({"previousAuthMethod": "wif"}, f, indent=2)
  f.write("\n")

# 1c. gcloud Workforce Identity Pool login config
login_cfg = {
    "universe_domain": "googleapis.com",
    "universe_cloud_web_domain": "cloud.google",
    "type": "external_account_authorized_user_login_config",
    "audience": f"//iam.googleapis.com/{provider}",
    "auth_url": "https://auth.cloud.google/authorize",
    "token_url": "https://sts.googleapis.com/v1/oauthtoken",
    "token_info_url": "https://sts.googleapis.com/v1/introspect",
}
with open(os.path.join(cfg_dir, "wif-login-config.json"), "w", encoding="utf-8") as f:
  json.dump(login_cfg, f, indent=2)
  f.write("\n")

# 1d. ~/.gemini/config/config.json
with open(os.path.join(cfg_dir, "config.json"), "w", encoding="utf-8") as f:
  json.dump({"userSettings": {"enableAdc": enable_adc}}, f, indent=2)
  f.write("\n")

# 1e. Patch gcp.project in settings.json if GCP_QUOTA_PROJECT is provided
if project_id:
  sp = os.path.join(cfg_dir, "settings.json")
  with open(sp, "r", encoding="utf-8") as f:
    sdata = json.load(f)
  sdata.setdefault("gcp", {})["project"] = project_id
  sdata["gcp"].setdefault("location", "global")
  with open(sp, "w", encoding="utf-8") as f:
    json.dump(sdata, f, indent=2)
    f.write("\n")
EOF_WIF
chmod 0644 "$BUNDLE_ROOT/configs/"*.json

# Optional system admin_settings.json
if [ "$INCLUDE_ADMIN_SETTINGS" = "1" ]; then
  if [ ! -f "$CONFIGS_DIR/admin_settings.json" ]; then
    echo "[ERROR] INCLUDE_ADMIN_SETTINGS=1 requires $CONFIGS_DIR/admin_settings.json" >&2
    exit 1
  fi
  install -m 0644 "$CONFIGS_DIR/admin_settings.json" "$BUNDLE_ROOT/configs/admin_settings.json"
fi

# 2. Bundle Antigravity CLI binary (lives in shared folder; symlinked to users)
agy_ver="config-only"
if [ "$BUNDLE_AGY_BINARY" = "1" ]; then
  if [ -n "$AGY_CLI_SRC" ]; then
    echo "Bundling local Antigravity CLI binary from $AGY_CLI_SRC..."
    install -m 0755 "$AGY_CLI_SRC" "$BUNDLE_ROOT/bin/agy-bin"
    agy_ver="local"
  else
    echo "Fetching Antigravity CLI manifest for linux_${arch}..."
    manifest_json="$(curl -fsSL "$MANIFEST_BASE_URL/manifests/linux_${arch}.json")"
    agy_ver="$(printf '%s' "$manifest_json" | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
    agy_url="$(printf '%s' "$manifest_json" | sed -n 's/.*"url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
    agy_sha="$(printf '%s' "$manifest_json" | sed -n 's/.*"sha512"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"

    echo "Downloading Antigravity CLI v${agy_ver} (${arch})..."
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
  fi

  # Thin shared wrapper inside <shared>/bin/agy (users symlink ~/.local/bin/agy -> <shared>/bin/agy)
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

# 3. Bundle Antigravity Desktop GUI (lives in shared <shared>/gui/; symlinked to users)
gui_bundled="no"
if [ "$BUNDLE_GUI" = "1" ]; then
  if [ -z "$GUI_SRC" ] && [ -n "$GUI_URL" ]; then
    echo "Downloading Antigravity Desktop GUI from $GUI_URL..."
    GUI_SRC="$WORK_DIR/gui_download"
    curl -fsSL -o "$GUI_SRC" "$GUI_URL"
  fi
  if [ -n "$GUI_SRC" ]; then
    mkdir -p "$BUNDLE_ROOT/gui"
    if [ -d "$GUI_SRC" ]; then
      echo "Bundling Antigravity Desktop GUI directory from $GUI_SRC..."
      cp -a "$GUI_SRC/." "$BUNDLE_ROOT/gui/"
    elif [[ "$GUI_SRC" == *.tar.gz ]] || [[ "$GUI_SRC" == *.tgz ]]; then
      echo "Extracting Antigravity Desktop GUI tarball from $GUI_SRC..."
      tar -xzf "$GUI_SRC" -C "$BUNDLE_ROOT/gui" --strip-components=1 2>/dev/null || tar -xzf "$GUI_SRC" -C "$BUNDLE_ROOT/gui"
    elif [[ "$GUI_SRC" == *.zip ]]; then
      echo "Extracting Antigravity Desktop GUI zip from $GUI_SRC..."
      unzip -q "$GUI_SRC" -d "$BUNDLE_ROOT/gui"
    else
      echo "[ERROR] Unsupported GUI_SRC format: $GUI_SRC (expected directory, .tar.gz, or .zip)" >&2
      exit 1
    fi

    # Locate antigravity executable inside gui/ (supports top-level or nested single folder)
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
    gui_bundled="yes"
  else
    echo "[INFO] GUI_SRC/GUI_URL not set; skipping Desktop GUI binary bundling (set GUI_SRC=/path/to/Antigravity-x64 to include GUI)."
  fi
fi

# 4. Bundle gcloud CLI (lives in shared <shared>/google-cloud-sdk/; symlinked to users)
gcloud_bundled="no"
if [ "$BUNDLE_GCLOUD" = "1" ]; then
  if [ -n "$GCLOUD_SRC" ]; then
    if [ -d "$GCLOUD_SRC" ]; then
      echo "Bundling local gcloud CLI from $GCLOUD_SRC..."
      cp -a "$GCLOUD_SRC" "$BUNDLE_ROOT/google-cloud-sdk"
    else
      echo "Extracting local gcloud tarball $GCLOUD_SRC..."
      tar -xzf "$GCLOUD_SRC" -C "$BUNDLE_ROOT"
    fi
  else
    gcloud_tar="google-cloud-cli-linux-${gcloud_arch}.tar.gz"
    gcloud_url="https://dl.google.com/dl/cloudsdk/channels/rapid/downloads/${gcloud_tar}"
    echo "Downloading gcloud CLI (${gcloud_arch}) for offline bundle..."
    curl -fsSL -o "$WORK_DIR/$gcloud_tar" "$gcloud_url"
    tar -xzf "$WORK_DIR/$gcloud_tar" -C "$BUNDLE_ROOT"
  fi
  if [ ! -x "$BUNDLE_ROOT/google-cloud-sdk/bin/gcloud" ]; then
    echo "[ERROR] Bundled gcloud binary not found at $BUNDLE_ROOT/google-cloud-sdk/bin/gcloud" >&2
    exit 1
  fi
  gcloud_bundled="yes"
fi

# 5. Generate standalone agy.sh inside the bundle (replaces install.sh)
cat << 'EOF_HEADER' > "$BUNDLE_ROOT/agy.sh"
#!/usr/bin/env bash
#
# agy.sh - Shared-Folder Enterprise Installer & WIF Onboarding Script for
# Google Antigravity (CLI + Desktop GUI + gcloud).
#
# Design:
#   - ALL binaries (agy, antigravity GUI, gcloud) remain in this global shared
#     network folder. Updating the shared folder updates every user automatically.
#   - ZERO external downloads occur during install; the ONLY external traffic
#     is Workforce Identity Federation (Okta / Ping) browser authentication.
#   - Creates symlinks in ~/.local/bin/{agy,antigravity,gcloud} pointing into
#     this shared folder and writes ONLY per-user config files under $HOME.
#   - Updates bash, zsh, and tcsh/csh profiles automatically.
#
set -euo pipefail

SHARED_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
EOF_HEADER

printf 'DEFAULT_PROJECT_ID="%s"\n' "$GCP_QUOTA_PROJECT" >> "$BUNDLE_ROOT/agy.sh"
printf 'DEFAULT_WIF_PROVIDER="%s"\n' "$WIF_PROVIDER" >> "$BUNDLE_ROOT/agy.sh"
printf 'DEFAULT_ENABLE_ADC="%s"\n' "$ENABLE_ADC" >> "$BUNDLE_ROOT/agy.sh"

cat << 'EOF_BODY' >> "$BUNDLE_ROOT/agy.sh"

BIN_DIR="${AGY_BIN_DIR:-$HOME/.local/bin}"
PROJECT_ID="${PROJECT_ID:-$DEFAULT_PROJECT_ID}"
FORCE_CONFIG="0"
SKIP_LOGIN="0"
LAUNCH_MODE=""
SYSTEM_MDM="0"
APP_ARGS=()

show_help() {
  cat <<EOF
Usage: $0 [options] [-- <app_args>...]

Links shared Antigravity binaries (CLI, GUI, gcloud) into your local bin dir,
seeds per-user configs under \$HOME, and runs Workforce Identity Federation
(WIF) browser sign-in with zero external downloads.

Options:
  --bin-dir <DIR>        Local symlink directory (default: $BIN_DIR)
  --project <PROJECT_ID> Override target GCP Project ID (default: ${DEFAULT_PROJECT_ID:-<prompt>})
  --skip-login           Install symlinks and local configs only (skip browser login)
  --force-config         Overwrite existing user settings.json / config.json
  --gui                  Launch Antigravity Desktop GUI after setup
  --cli                  Launch Antigravity CLI (agy) after setup
  --system-mdm           (Requires sudo) Also install /etc/antigravity/admin_settings.json
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bin-dir)      BIN_DIR="$2"; shift 2 ;;
    --project)      PROJECT_ID="$2"; shift 2 ;;
    --skip-login)   SKIP_LOGIN="1"; shift ;;
    --force-config|--force) FORCE_CONFIG="1"; shift ;;
    --gui)          LAUNCH_MODE="gui"; shift ;;
    --cli)          LAUNCH_MODE="cli"; shift ;;
    --system-mdm)   SYSTEM_MDM="1"; shift ;;
    -h|--help)      show_help; exit 0 ;;
    --)             shift; APP_ARGS+=("$@"); break ;;
    *)              echo "[ERROR] Unknown flag: $1" >&2; exit 1 ;;
  esac
done

resolve_python() {
  if command -v python3 >/dev/null 2>&1; then
    command -v python3
  elif [ -x "$SHARED_DIR/google-cloud-sdk/platform/bundledpythonunix/bin/python3" ]; then
    echo "$SHARED_DIR/google-cloud-sdk/platform/bundledpythonunix/bin/python3"
  else
    echo "[ERROR] python3 not found (checked PATH and shared gcloud bundled Python)." >&2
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

# Optional root-only MDM policy install
if [ "$SYSTEM_MDM" = "1" ]; then
  if [ "$(id -u)" -ne 0 ]; then
    echo "[ERROR] --system-mdm requires root (run: sudo $0 --system-mdm)." >&2
    exit 1
  fi
  if [ ! -f "$SHARED_DIR/configs/admin_settings.json" ]; then
    echo "[ERROR] $SHARED_DIR/configs/admin_settings.json is not in this bundle." >&2
    exit 1
  fi
  mkdir -p -m 0755 /etc/antigravity
  install -m 0644 "$SHARED_DIR/configs/admin_settings.json" /etc/antigravity/admin_settings.json
  echo "[SUCCESS] Installed /etc/antigravity/admin_settings.json"
  exit 0
fi

# 1. Create symlinks in local BIN_DIR pointing to binaries in the global shared folder
mkdir -p "$BIN_DIR"
if [ -x "$SHARED_DIR/bin/agy" ]; then
  ln -sfn "$SHARED_DIR/bin/agy" "$BIN_DIR/agy"
  echo "[INFO] Symlinked CLI:    $BIN_DIR/agy -> $SHARED_DIR/bin/agy"
fi
if [ -x "$SHARED_DIR/bin/antigravity" ]; then
  ln -sfn "$SHARED_DIR/bin/antigravity" "$BIN_DIR/antigravity"
  echo "[INFO] Symlinked GUI:    $BIN_DIR/antigravity -> $SHARED_DIR/bin/antigravity"
fi
if [ -x "$SHARED_DIR/google-cloud-sdk/bin/gcloud" ]; then
  ln -sfn "$SHARED_DIR/google-cloud-sdk/bin/gcloud" "$BIN_DIR/gcloud"
  echo "[INFO] Symlinked gcloud: $BIN_DIR/gcloud -> $SHARED_DIR/google-cloud-sdk/bin/gcloud"
fi

# 2. Seed per-user local configuration files under $HOME (zero binaries copied locally)
mkdir -p -m 0700 \
  "$HOME/.gemini" \
  "$HOME/.gemini/config" \
  "$HOME/.gemini/antigravity-cli" \
  "$HOME/.gemini/antigravity-cli/cache" \
  "$HOME/.config/antigravity" \
  "$HOME/.config/Antigravity/User"

copy_user_cfg "$SHARED_DIR/configs/settings.json" "$HOME/.gemini/antigravity-cli/settings.json"
copy_user_cfg "$SHARED_DIR/configs/wif-login-config.json" "$HOME/.config/antigravity/wif-login-config.json"
copy_user_cfg "$SHARED_DIR/configs/config.json" "$HOME/.gemini/config/config.json"

# Seed WIF provider hint for BOTH CLI and Desktop GUI
seed_if_absent "$SHARED_DIR/configs/onboarding.json" "$HOME/.gemini/antigravity-cli/cache/onboarding.json"
seed_if_absent "$SHARED_DIR/configs/wif-provider-seed.json" "$HOME/.gemini/antigravity-cli/antigravity-oauth-token"
seed_if_absent "$SHARED_DIR/configs/wif-provider-seed.json" "$HOME/.gemini/jetski-standalone-oauth-token"

PY="$(resolve_python)"

# Disable GUI update checks & hide title-bar update button in user settings
"$PY" - "$HOME/.config/Antigravity/User/settings.json" << 'EOF_GUI_SETTINGS'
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
EOF_GUI_SETTINGS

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

# 5. Optional launch (--gui or --cli)
if [ "$DEFAULT_ENABLE_ADC" = "1" ]; then
  export AGY_ADC_AUTH="true"
else
  unset AGY_ADC_AUTH || true
fi
unset GOOGLE_APPLICATION_CREDENTIALS || true

if [ "$LAUNCH_MODE" = "gui" ]; then
  if [ ! -x "$BIN_DIR/antigravity" ]; then
    echo "[ERROR] Desktop GUI is not bundled in $SHARED_DIR." >&2
    exit 1
  fi
  exec "$BIN_DIR/antigravity" "${APP_ARGS[@]}"
elif [ "$LAUNCH_MODE" = "cli" ]; then
  if [ ! -x "$BIN_DIR/agy" ]; then
    echo "[ERROR] CLI is not bundled in $SHARED_DIR." >&2
    exit 1
  fi
  exec "$BIN_DIR/agy" "${APP_ARGS[@]}"
fi

echo ""
echo "[SUCCESS] Setup complete! Binaries stay in $SHARED_DIR and are symlinked in $BIN_DIR."
echo "          Run 'antigravity' for Desktop GUI or 'agy' for CLI."
EOF_BODY
chmod 0755 "$BUNDLE_ROOT/agy.sh"

# 6. Create .zip archive preserving symlinks & Unix executable permissions
OUT_DIR="${OUT_DIR:-$ROOT_DIR/dist}"
mkdir -p "$OUT_DIR"
ZIP_PATH="$OUT_DIR/${BUNDLE_NAME}.zip"
rm -f "$ZIP_PATH"

if command -v zip >/dev/null 2>&1; then
  (cd "$WORK_DIR" && zip -yqr "$ZIP_PATH" "$BUNDLE_NAME")
else
  python3 - "$WORK_DIR" "$BUNDLE_NAME" "$ZIP_PATH" << 'EOF_PYZIP'
import os, stat, sys, zipfile

work_dir, bundle_name, zip_path = sys.argv[1], sys.argv[2], sys.argv[3]
root = os.path.join(work_dir, bundle_name)
with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
  for dirpath, dirnames, filenames in os.walk(root):
    dirnames.sort()
    for fname in sorted(filenames):
      full = os.path.join(dirpath, fname)
      rel = os.path.relpath(full, work_dir)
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

echo "Offline shared-folder ZIP bundle ready (agy=${agy_ver}, gui=${gui_bundled}, gcloud=${gcloud_bundled}): $ZIP_PATH"
