---
name: antigravity-enterprise-deploy
description: >-
  Generates portable enterprise Linux installer .zip bundles (default, bundling
  the agy binary, pre-seeded JSON settings files, and install.sh) or optional OS
  packages (Red Hat RPM via dnf/rpmbuild), plus 1-step Workforce Identity
  Federation (WIF) authentication setups with Ping Identity (PingFederate,
  PingOne) or Okta (OIDC and SAML 2.0) for Google Antigravity (agy). Use when
  packaging or deploying Google Antigravity (agy) as a standalone zip installer
  or optional RHEL/Rocky/AlmaLinux/Fedora RPM, configuring
  ~/.gemini/antigravity-cli/settings.json, ~/.gemini/config/config.json, or
  optional /etc/antigravity/admin_settings.json, or integrating Ping Identity
  or Okta with Google Cloud WIF so end users sign in with a 1-step browser
  redirect and zero gcloud dependency. Don't use for consumer personal Gmail
  onboarding, Compute Engine VM capacity reservations, or unrelated developer
  CLIs.
---

# Google Antigravity (`agy`) Enterprise `.zip` Bundle, 1-Step WIF (Ping & Okta) & Optional RPM

Produces **portable `.zip` installer bundles by default** (`bin/agy-bin` + pre-seeded `.json` files + `install.sh` — **zero `gcloud` CLI, zero OS package manager, and zero MDM required**) so end users simply launch `agy`, press **`Enter`** on **`> 1. Continue with <ping-or-okta>`**, and get redirected straight to **Ping Identity** or **Okta** in their browser.

## Default vs. Optional Packaging Modes

- **Default Mode — Offline Shared-Folder `.zip` Bundle (`scripts/build-bundle.sh`):**
  Champion installs and signs into Antigravity manually once, then runs `./scripts/build-bundle.sh --shared-path <REMOTE_SHARED_PATH>` (the **only** required input). The script auto-harvests `WIF_PROVIDER`, `GCP_QUOTA_PROJECT`, `ENABLE_ADC`, local non-secret configs (strictly stripping all personal OAuth tokens/secrets so secrets always stay with the user), and local CLI + Desktop GUI + `gcloud` binaries into `dist/antigravity-enterprise-bundle-linux-<arch>.zip` without writing to `SHARED_PATH`. Team lead unzips the `.zip` once into `SHARED_PATH`; each dev runs `<SHARED_PATH>/agy.sh` (zero `sudo`, zero external downloads — only WIF authentication), which symlinks `~/.local/bin/{agy,antigravity,gcloud}` to `SHARED_PATH` (zero local binaries), writes only per-user configs and tokens under `$HOME`, updates `bash`/`zsh`/`tcsh` profiles, and runs WIF browser SSO.
- **Optional Mode — Native Red Hat `.rpm` Package (`scripts/build-rpm.sh`):**
  Use **only** when the user explicitly requests a `.rpm` package for `dnf` / `yum` / Red Hat Satellite.

## Critical Gotchas (Prevent Silent Misconfigurations)

1. **Pre-Seeding WIF & Locking Enterprise Login (`authControls` vs. User-Level Seeds):**
   - **Zero-`sudo` user-level seed:** `agy.sh` seeds `~/.config/Antigravity/app_storage.json` (Electron Desktop Hub `nativeStorage`) and `~/.gemini/antigravity/client_storage.json` (`agy.onboarding.lastLoginStrategy: "wif"` + `agy.onboarding.lastWifProvider`, so Desktop GUI opens directly to Enterprise SSO with the WIF provider pre-filled — zero manual typing), `~/.gemini/antigravity-cli/cache/onboarding.json` (`{"previousAuthMethod": "wif"}`), `~/.gemini/antigravity-cli/antigravity-oauth-token` (`saved_wif_provider`), and `~/.gemini/jetski-standalone-oauth-token` (`saved_wif_provider`) only if absent so active tokens/settings are never overwritten.
   - **Optional 1-time IT `/etc/antigravity/admin_settings.json` (`sudo ./agy.sh --system-mdm`):** Plain JSON file (`0644`, `root:root` — **no CA signing or MDM software required**). Supports `authControls` (`disableConsumerLogin: true`, `wifProvider`, `licenseType: "enterprise"|"paygo"`, and `gcpProjectId` + `gcpLocation: "global"|"us"|"eu"`). Locking `authControls` blocks personal Gmail sign-in, locks SSO/ADC to the WIF provider, and auto-binds the user's **Gemini Enterprise** subscription (even under `gcloud` ADC mode) with zero PayGo fallback.
   - **Fail-closed guardrails:** `admin_settings.json` enforces `additionalProperties: false`; must be world-readable `0644` (a `0600` root-only file blocks all sign-ins); `gcpProjectId` and `gcpLocation` must always be paired together with `licenseType`; `gcpLocation` must match the exact subscription region (`"us"`, `"eu"`, or `"global"` — a mismatch prevents auto-binding); and for Gemini Enterprise users, runtime controls like `pluginControls` are managed in Google Cloud Console (ignored in local `admin_settings.json`). Without `/etc/antigravity/admin_settings.json` (zero-`sudo` mode), users click **Gemini Enterprise -> Next** once on first login and Antigravity persists the selection locally thereafter.
2. **Optional Corporate Proxy Support (Never Hardcoded) & Firefox Reuse Trap:**
   - Pass `--use-proxy` (auto-captures the current shell's `http_proxy`/`https_proxy`/`no_proxy`) or explicit `--http-proxy <URL>`, `--https-proxy <URL>`, `--no-proxy <LIST>` to `build-bundle.sh` or `agy.sh` (or `--no-proxy-config` to opt out). No proxy URLs are ever hardcoded in scripts or templates.
   - Antigravity and `gcloud` honor standard `http_proxy`/`https_proxy`/`HTTP_PROXY`/`HTTPS_PROXY`/`no_proxy`/`NO_PROXY` env vars automatically (no LLM gateway required). Always include `127.0.0.1,localhost,::1` in `no_proxy` (auto-enforced by `build-bundle.sh` and `agy.sh`) so the local OAuth callback and Electron <-> language server bridge stay local.
   - **Firefox caveat:** If Firefox is already running on a VNC/VDI desktop without proxy env vars set, launching Antigravity from a proxy-configured shell reuses the old Firefox process and fails with `PR_CONNECT_RESET_ERROR` on `auth.cloud.google`. Close existing Firefox windows first (or configure Firefox **Settings -> Network Settings -> Use system proxy settings**).
3. **Defense-in-Depth Consumer Endpoint Denylist (Corporate Proxy / Firewall):**
   - Alongside `admin_settings.json` (`disableConsumerLogin: true`), block these 4 consumer endpoints at the corporate proxy/firewall for full enforcement against personal accounts: `daily-cloudcode-pa.googleapis.com`, `aicode.googleapis.com`, `generativelanguage.googleapis.com`, and `play.googleapis.com`.
4. **NFS `$HOME` Disk Quota Gotcha (`Unknown system error -122, close`):**
   - On Linux VMs with NFS-mounted `$HOME` directories, Linux `errno 122` (`EDQUOT`, disk quota exceeded) can surface on `close(2)` when Electron flushes `~/.config/Antigravity/` at shutdown, triggering an uncaught main-process dialog. Check `quota -s` and `du -sh ~/.config/Antigravity ~/.gemini` to verify free home quota.
5. **Exact `agy` User Settings Path (`~/.gemini/antigravity-cli/settings.json`):**
   `agy` reads CLI preferences from `~/.gemini/antigravity-cli/settings.json` (`0600`), **not** bare `~/.gemini/settings.json`.
6. **`AGY_CLI_DISABLE_AUTO_UPDATE` Requires Literal Lowercase `"true"`:**
   Export `AGY_CLI_DISABLE_AUTO_UPDATE="true"` (literal lowercase `"true"` — `"1"` does **not** disable self-update checks).
7. **Optional `/etc/antigravity/admin_settings.json` (`sudo ./agy.sh --system-mdm`):**
   `build-bundle.sh` always includes a schema-compliant `configs/admin_settings.json` (with `authControls`, `featureControls.remoteControlEnabled: false`, and `browserControls.javascriptExecutionPolicy: "request_review"`, leaving `agentControls` uncapped so Turbo mode remains available). Regular `./agy.sh` never requires `sudo`; IT can optionally run `sudo <shared>/agy.sh --system-mdm` once per VM to enforce pre-login WIF + Gemini Enterprise seat auto-binding.
8. **Non-Interactive SSH Safety:**
   Non-login SSH commands (`ssh host agy ...`) skip `~/.bashrc` and `/etc/profile.d/*.sh`. Both `build-bundle.sh` and `build-rpm.sh` install a lightweight `agy` wrapper that idempotently seeds missing `0600` user files right before `exec`.

## Configuration & Pre-Seed File Map

| Linux File Path | Included in Default WIF `.zip`? | Purpose |
| :--- | :--- | :--- |
| `~/.gemini/antigravity-cli/settings.json` | **Yes** (`0600`) | Pre-populates `gcp` (`project`, `location`), `toolPermission`, `enableTerminalSandbox`, `permissions` |
| `~/.config/Antigravity/app_storage.json` & `~/.gemini/antigravity/client_storage.json` | **Yes, when `WIF_PROVIDER` set** (`0600`, merge-if-absent) | Pre-seeds `agy.onboarding.lastLoginStrategy: "wif"` and `agy.onboarding.lastWifProvider` (plus legacy `jetski.onboarding.*` keys) so Electron Desktop Hub opens directly to Enterprise SSO with the WIF provider string pre-filled (zero `sudo`, zero typing) |
| `~/.gemini/antigravity-cli/cache/onboarding.json` | **Yes, when `WIF_PROVIDER` set** (`0600`) | Sets `{"previousAuthMethod": "wif"}` so `agy` shows 1-step `Continue with <provider>` on first run |
| `~/.gemini/antigravity-cli/antigravity-oauth-token` | **Yes, when `WIF_PROVIDER` set** (`0600`, seed-if-absent) | Pre-populates `saved_wif_provider` (works even with Linux OS Keyring because empty keyrings fall back to file storage on first run) |
| `wif-login-config.json` & `~/.gemini/config/config.json` | **Optional (`INCLUDE_WIF_ADC=1`)** | Alternative `gcloud` ADC flow (`enableAdc: true` + `AGY_ADC_AUTH="true"`); **requires `gcloud` CLI** |
| `/etc/antigravity/admin_settings.json` | **Optional (`INCLUDE_ADMIN_SETTINGS=1`)** | Root-only (`0644`, `root:root`) governance locks across `agy`, Desktop App, VS Code, JetBrains, and Zed |

## Workflow Router

1. **Default Action — Export the Offline Shared-Folder `.zip` Bundle (`--shared-path` Only):**
   After installing and signing into Antigravity once on your workstation, run the [offline ZIP bundle builder](scripts/build-bundle.sh) passing only the remote shared folder path where binaries will live:
   ```bash
   # Auto-harvests local WIF provider, project, non-secret settings, CLI, GUI & gcloud (strips all tokens/secrets)
   ./scripts/build-bundle.sh --shared-path /vols/tools/antigravity

   # Optional: capture corporate proxy settings (never hardcoded) and exact subscription region (global|us|eu)
   ./scripts/build-bundle.sh \
     --shared-path /vols/tools/antigravity \
     --gcp-location us \
     --http-proxy http://proxy.corp.example.com:3128 \
     --no-proxy "*.corp.example.com,example.okta.com"
   # (Or pass --use-proxy to inherit your current shell's http_proxy/https_proxy/no_proxy)

   # Deployment:
   #   1) Team lead unzips the .zip once into /vols/tools/antigravity (binaries stay remote/shared)
   #   2) Each dev runs /vols/tools/antigravity/agy.sh (no sudo, zero external downloads except WIF SSO;
   #      users can also pass --http-proxy / --no-proxy / --use-proxy / --no-proxy-config at install time):
   #      symlinks ~/.local/bin/{agy,antigravity,gcloud} -> /vols/tools/antigravity/...,
   #      seeds local ~/.gemini configs, updates bash/zsh/tcsh PATH (+ optional proxy), and runs WIF SSO!
   ```
2. **Ping Identity (`PingFederate` / `PingOne`) & Okta Workforce Pool Setup:**
   Read the [Ping Identity and Okta WIF authentication guide](references/wif-authentication.md) for side-by-side SAML 2.0 & OIDC Workforce Pool setup, Cloud IAM `principalSet` bindings, firewall allowlists, and the optional `gcloud` ADC alternative ([WIF login config example](assets/configs/wif-login-config.example.json) and [desktop ADC config template](assets/configs/user_app_config.json)).
   For zero-`sudo`, zero-`gcloud` native WIF setup and launch (CLI or Desktop GUI) that automatically binds a **Gemini Enterprise (GE)** subscription (avoiding PayGo-only ambient ADC), use the universal launcher [scripts/agy-wif.sh](scripts/agy-wif.sh).
   For environments specifically requiring the PayGo `gcloud` ADC flow on Linux, use [scripts/agy-wif-adc.sh](scripts/agy-wif-adc.sh): it auto-installs `gcloud` locally (zero `sudo`, `--gcloud-dir`) if missing, auto-installs `agy` into a custom `--agy-dir` if missing, runs `gcloud auth application-default login --disable-quota-project` with automatic browser redirect (no manual auth-code copy/paste), injects `quota_project_id` directly into ADC so models load after app restarts, and seeds `~/.gemini/config/config.json` and `~/.gemini/antigravity-cli/settings.json`.
3. **Optional Native Red Hat `.rpm` Package (`dnf` / `rpmbuild`):**
   Only when requested instead of `.zip`, read the [optional RHEL RPM packaging guide](references/rhel-rpm-packaging.md) and use the [optional RPM build script](scripts/build-rpm.sh), [RPM spec template](assets/google-antigravity-config.spec), and optional [admin policy template](assets/configs/admin_settings.json).

## Public Documentation References

- **Antigravity in the Enterprise (Licensing, WIF & ADC):** https://antigravity.google/docs/enterprise
- **Antigravity CLI Install, Reference & Settings:** https://antigravity.google/docs/cli/install · https://antigravity.google/docs/cli/reference · https://antigravity.google/docs/settings · https://antigravity.google/docs/permissions
- **Workforce Identity Federation with PingFederate & PingOne AIC:** https://docs.cloud.google.com/iam/docs/workforce-federation-pingfederate · https://docs.cloud.google.com/iam/docs/workforce-federation-pingone-aic · https://docs.cloud.google.com/iam/docs/workforce-federation-oidc-saml
- **Workforce Identity Federation with Okta & `create-login-config`:** https://docs.cloud.google.com/iam/docs/workforce-sign-in-okta · https://docs.cloud.google.com/iam/docs/configuring-workforce-identity-federation · https://docs.cloud.google.com/sdk/gcloud/reference/iam/workforce-pools/create-login-config
- **Enterprise Gateway & Linux `/etc/antigravity/admin_settings.json` Precedence:** https://docs.cloud.google.com/gemini/enterprise/docs/ai-developer-tools/deploy-enterprise-gateway#deploy-mdm · https://docs.cloud.google.com/docs/security/compliance/deploy-antigravity-us-public-sector
