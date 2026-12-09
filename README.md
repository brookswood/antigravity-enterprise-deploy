# `antigravity-enterprise-deploy` — Agent Skill

An open-source [Agent Skill](https://agentskills.io) for generating **portable enterprise Linux `.zip` installer bundles (default)**, **1-step Workforce Identity Federation (WIF)** login setups for **Ping Identity (`PingFederate` / `PingOne`) and Okta**, and **optional** native Red Hat `.rpm` packages (`dnf` / `rpmbuild`) for **Google Antigravity (`agy`)** — with **zero `gcloud` CLI required**.

![Google Antigravity Workforce Identity Architecture](docs/images/antigravity-okta-wif-architecture.png)

## 1-to-2 Step End-User Login Experience (Zero `gcloud`, Zero Provider String Typing)

When built with `WIF_PROVIDER="locations/global/workforcePools/{pool_id}/providers/{provider_id}"`, `install.sh` pre-seeds `~/.gemini/antigravity-cli/settings.json`, `cache/onboarding.json`, and `antigravity-oauth-token` (`saved_wif_provider`). For end users:

1. **Step 1:** Run `agy` — the pre-selected top choice is already **`> 1. Continue with <ping-or-okta-idp>`**. Press **`Enter`**.
2. **Step 2:** Browser opens automatically and redirects straight to **Ping Identity** or **Okta** SSO + MFA. Done!

## Install the Skill

### Google Antigravity (`agy`)

```bash
git clone https://github.com/brookswood/antigravity-enterprise-deploy.git \
  ~/.gemini/config/skills/antigravity-enterprise-deploy
```

### Agent Skills CLI (`npx skills`)

```bash
npx skills add brookswood/antigravity-enterprise-deploy
```

## Quick Start: Export an Offline Shared-Folder `.zip` Bundle (`agy.sh`)

```bash
# 1. Offline shared-folder .zip — install & sign in once manually, then pass ONLY --shared-path:
#    Auto-harvests local WIF provider, project, non-secret settings (strips all tokens/secrets),
#    CLI, Desktop GUI & gcloud into a self-contained .zip. Admin unzips into SHARED_PATH; devs run
#    <SHARED_PATH>/agy.sh (zero sudo, zero external downloads — only WIF SSO; binaries stay shared via symlinks)
./scripts/build-bundle.sh --shared-path /vols/tools/antigravity

# 1b. Optional: include corporate proxy settings (never hardcoded) and exact subscription region (global|us|eu)
./scripts/build-bundle.sh \
  --shared-path /vols/tools/antigravity \
  --gcp-location us \
  --http-proxy http://proxy.corp.example.com:3128 \
  --no-proxy "*.corp.example.com,example.okta.com"
# Or pass --use-proxy to inherit your current shell's http_proxy/https_proxy/no_proxy.
# End users can also pass --http-proxy / --no-proxy / --use-proxy / --no-proxy-config to agy.sh.

# 2. Universal zero-sudo, zero-gcloud native WIF launcher (binds Gemini Enterprise subscription automatically)
./scripts/agy-wif.sh \
  --pool-id example-workforce-pool \
  --provider-id example-okta-provider \
  --gui   # or omit --gui for CLI

# 3. Optional PayGo gcloud ADC bootstrap script (auto-installs gcloud & agy locally if missing)
./scripts/agy-wif-adc.sh \
  --pool-id example-workforce-pool \
  --provider-id example-okta-provider \
  --project example-gcp-project \
  --agy-dir ~/.local/bin

# 4. Optional Red Hat RPM instead of .zip
WIF_PROVIDER="locations/global/workforcePools/example-workforce-pool/providers/ping-sso" \
  ./scripts/build-rpm.sh
```

![Google Antigravity Optional Red Hat RPM Architecture](docs/images/antigravity-rpm-architecture.png)

## Repository Structure

```text
antigravity-enterprise-deploy/
├── SKILL.md                                    # Router, schema guardrails & precedence map
├── references/
│   ├── wif-authentication.md                   # Ping Identity (PingFederate/PingOne) & Okta WIF guide
│   └── rhel-rpm-packaging.md                   # Optional Red Hat DNF/RPM packaging guide
├── scripts/
│   ├── agy-wif.sh                              # Universal zero-sudo, zero-gcloud native WIF launcher (GE subscription, GUI + CLI)
│   ├── agy-wif-adc.sh                          # Optional PayGo gcloud ADC launcher (auto-installs gcloud & agy)
│   ├── build-bundle.sh                         # Default exporter: offline shared-folder .zip (CLI + GUI + gcloud + agy.sh)
│   └── build-rpm.sh                            # Optional exporter: native Red Hat .rpm (rpmbuild)
└── assets/
    ├── google-antigravity-config.spec          # Optional RPM spec (base + optional admin-policy)
    └── configs/
        ├── agy-cli-settings.json               # Template for ~/.gemini/antigravity-cli/settings.json
        ├── onboarding.json                     # Pre-seeds 1-step WIF fast sign-in menu
        ├── wif-provider-seed.example.json      # Pre-seeds saved_wif_provider (Ping or Okta)
        ├── wif-login-config.example.json       # Optional Pattern B gcloud ADC template
        ├── user_app_config.json                # Optional ~/.gemini/config/config.json (enableAdc)
        └── admin_settings.json                 # Optional /etc/antigravity/admin_settings.json template
```

## License

[Apache-2.0](LICENSE)
