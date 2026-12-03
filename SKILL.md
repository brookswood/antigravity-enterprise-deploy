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
  Exports `dist/antigravity-enterprise-bundle-linux-<arch>.zip` packing **everything needed at build time** — Antigravity CLI (`bin/agy-bin` + `bin/agy`), optional Desktop GUI (`gui/` + `bin/antigravity` via `GUI_SRC`), bundled `gcloud` (`google-cloud-sdk/`), WIF configs (`configs/`), and **`agy.sh`**. Unzip once into a global shared network folder (e.g., `/vols/tools/antigravity`); each user runs `<shared>/agy.sh` (zero `sudo`, zero external downloads — only WIF authentication reaches out), which **keeps all binaries in the shared folder**, creates `~/.local/bin/{agy,antigravity,gcloud}` symlinks pointing to the shared binaries, seeds local `$HOME` configs (including both CLI and Desktop GUI `saved_wif_provider` hints), updates `bash`/`zsh`/`tcsh` profiles, and runs browser-redirect WIF login.
- **Optional Mode — Native Red Hat `.rpm` Package (`scripts/build-rpm.sh`):**
  Use **only** when the user explicitly requests a `.rpm` package for `dnf` / `yum` / Red Hat Satellite.

## Critical Gotchas (Prevent Silent Misconfigurations)

1. **How 1-Step WIF Redirect Works Without `gcloud` CLI:**
   Neither `settings.json` nor `admin_settings.json` accepts a `wifProvider` key (`admin_settings.json` enforces `additionalProperties: false`; `settings.json` ignores unknown keys). To give end users a **1-step redirect straight to Ping or Okta** with **zero `gcloud` CLI and zero manual provider typing**, pass `WIF_PROVIDER="locations/global/workforcePools/{pool_id}/providers/{provider_id}"` to `scripts/build-bundle.sh`. That pre-seeds three `0600` files under `~/.gemini/antigravity-cli/` (only if absent so active tokens are never overwritten):
   - `settings.json`: pre-fills `gcp.project` and `gcp.location` (`"global"`).
   - `cache/onboarding.json`: `{"previousAuthMethod": "wif"}` ([onboarding seed template](assets/configs/onboarding.json)).
   - `antigravity-oauth-token`: `{"saved_wif_provider": "locations/global/workforcePools/{pool_id}/providers/{provider_id}"}` ([WIF provider seed example](assets/configs/wif-provider-seed.example.json)).
   On first launch, `agy` immediately highlights **`> 1. Continue with {provider_id}`** — the user presses `Enter` once and is redirected straight to Ping or Okta SSO!
2. **Exact `agy` User Settings Path (`~/.gemini/antigravity-cli/settings.json`):**
   `agy` reads CLI preferences from `~/.gemini/antigravity-cli/settings.json` (`0600`), **not** bare `~/.gemini/settings.json`.
3. **`AGY_CLI_DISABLE_AUTO_UPDATE` Requires Literal Lowercase `"true"`:**
   Export `AGY_CLI_DISABLE_AUTO_UPDATE="true"` (literal lowercase `"true"` — `"1"` does **not** disable self-update checks).
4. **MDM & `/etc/antigravity/admin_settings.json` Are Strictly Optional:**
   Omit `admin_settings.json` (`INCLUDE_ADMIN_SETTINGS=0`, default) unless you need root-locked (`0644`, `root:root`) governance ceilings (`agentControls`, `browserControls`, `mcpControls`, `pluginControls`, `featureControls`), JetBrains/Zed file policy, or a custom Enterprise Gateway (`gateway.enabled: true`).
5. **Non-Interactive SSH Safety:**
   Non-login SSH commands (`ssh host agy ...`) skip `~/.bashrc` and `/etc/profile.d/*.sh`. Both `build-bundle.sh` and `build-rpm.sh` install a lightweight `agy` wrapper that idempotently seeds missing `0600` user files right before `exec`.

## Configuration & Pre-Seed File Map

| Linux File Path | Included in Default WIF `.zip`? | Purpose |
| :--- | :--- | :--- |
| `~/.gemini/antigravity-cli/settings.json` | **Yes** (`0600`) | Pre-populates `gcp` (`project`, `location`), `toolPermission`, `enableTerminalSandbox`, `permissions` |
| `~/.gemini/antigravity-cli/cache/onboarding.json` | **Yes, when `WIF_PROVIDER` set** (`0600`) | Sets `{"previousAuthMethod": "wif"}` so `agy` shows 1-step `Continue with <provider>` on first run |
| `~/.gemini/antigravity-cli/antigravity-oauth-token` | **Yes, when `WIF_PROVIDER` set** (`0600`, seed-if-absent) | Pre-populates `saved_wif_provider` (works even with Linux OS Keyring because empty keyrings fall back to file storage on first run) |
| `wif-login-config.json` & `~/.gemini/config/config.json` | **Optional (`INCLUDE_WIF_ADC=1`)** | Alternative `gcloud` ADC flow (`enableAdc: true` + `AGY_ADC_AUTH="true"`); **requires `gcloud` CLI** |
| `/etc/antigravity/admin_settings.json` | **Optional (`INCLUDE_ADMIN_SETTINGS=1`)** | Root-only (`0644`, `root:root`) governance locks across `agy`, Desktop App, VS Code, JetBrains, and Zed |

## Workflow Router

1. **Default Action — Export the Offline Shared-Folder `.zip` Bundle (`agy.sh` + CLI + GUI + `gcloud`):**
   Run the [offline ZIP bundle builder](scripts/build-bundle.sh) with your Ping Identity or Okta WIF provider resource name (and `GUI_SRC` pointing to the unpacked Desktop GUI folder or archive):
   ```bash
   # Recommended: 100% offline-ready shared-folder .zip (always WIF, zero downloads at user install time)
   WIF_PROVIDER="locations/global/workforcePools/example-workforce-pool/providers/example-okta" \
   GCP_QUOTA_PROJECT="example-gcp-project" \
   GUI_SRC="/path/to/Antigravity-x64" \
     ./scripts/build-bundle.sh

   # Deployment:
   #   1) Team lead unzips once into a global shared network folder (e.g. /vols/tools/antigravity)
   #   2) Each dev runs /vols/tools/antigravity/agy.sh (no sudo) -> symlinks CLI/GUI/gcloud to shared
   #      folder, seeds local ~/.gemini configs, updates bash/zsh/tcsh PATH, and runs Okta/Ping WIF SSO!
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
