# Next release: use the magrathean.uk/solutions URLs

Release trigger (1 October 2026). Before or as part of the **next release** of
anything built from this repository, replace the former product-site URLs and
support addresses below. The former domains currently 301 to the new pages, but
those redirects end when the domains lapse (most expire in May 2027). Delete
this file once every reference is updated and released.

| Former | Current |
| --- | --- |
| `https://auditex.hu/<path>` | `https://magrathean.uk/solutions/auditex/<path>` |
| `https://codexex.eu/<path>` | `https://magrathean.uk/solutions/codexex/<path>` |
| `https://nodexapp.eu/<path>` | `https://magrathean.uk/solutions/nodex/<path>` |
| `https://termexapp.eu/<path>` | `https://magrathean.uk/solutions/termex/<path>` |
| `https://teslacam.eu/<path>` | `https://magrathean.uk/solutions/tescam/<path>` |
| `https://teslatlas.eu/<path>` | `https://magrathean.uk/solutions/teslatlas/<path>` (old `/privacy/` and `/terms/` → `/app/privacy/`, `/app/terms/`; donate → `https://magrathean.uk/donate/?product=teslatlas`) |
| `https://magrathean.uk/apps/<slug>/` | `https://magrathean.uk/solutions/<slug>/` |
| Product support e-mail | `contact+<slug>@magrathean.uk` (`auditex`, `codexex`, `nodex`, `termex`, `tescam`, `teslatlas`); `contact+teslacam@` becomes `contact+tescam@` |

Also update the App Store Connect marketing, support and privacy URLs for each
app. Historical records (release-key files, changelogs, archived plans) may keep
their original URLs when the value is part of the record.

## References found in this repository

- `.github/SUPPORT.md:18` — `- [Privacy policy](https://termexapp.eu/privacy/) and [terms of service](https://termexapp.eu/terms/).`
- `LICENSE:18` — `(https://termexapp.eu/terms/), not by this licence.`
- `README.md:10` — `<a href="https://termexapp.eu">Website</a> ·`
- `README.md:12` — `<a href="https://termexapp.eu/privacy/">Privacy</a>`
- `README.md:83` — `[terms of use](https://termexapp.eu/terms/) for the full conditions, including port`
- `Termex/Features/Paywall/PaywallView.swift:274` — `if let url = URL(string: "https://termexapp.eu/terms/") {`
- `Termex/Features/Paywall/PaywallView.swift:279` — `if let url = URL(string: "https://termexapp.eu/privacy/") {`
- `Termex/Features/Settings/SettingsView.swift:813` — `if let termsURL = URL(string: "https://termexapp.eu/terms/") {`
- `Termex/Features/Settings/SettingsView.swift:816` — `if let privacyURL = URL(string: "https://termexapp.eu/privacy/") {`
- `marketing/app-store/v3.0.0/metadata/en-GB/description.txt:53` — `Privacy Policy: https://termexapp.eu/privacy/`
- `marketing/app-store/v3.0.0/metadata/en-GB/description.txt:54` — `Terms of Use (EULA): https://termexapp.eu/terms/`
- `marketing/app-store/v3.0.0/metadata/en-US/description.txt:7` — `Privacy Policy: https://termexapp.eu/privacy/`
- `marketing/app-store/v3.0.0/metadata/en-US/description.txt:8` — `Terms of Use (EULA): https://termexapp.eu/terms/`
- `marketing/app-store/v3.1.0/metadata/en-GB/description.txt:53` — `Privacy Policy: https://termexapp.eu/privacy/`
- `marketing/app-store/v3.1.0/metadata/en-GB/description.txt:54` — `Terms of Use (EULA): https://termexapp.eu/terms/`
- `marketing/app-store/v3.1.0/metadata/en-US/description.txt:7` — `Privacy Policy: https://termexapp.eu/privacy/`
- `marketing/app-store/v3.1.0/metadata/en-US/description.txt:8` — `Terms of Use (EULA): https://termexapp.eu/terms/`
- `marketing/app-store/v4.0.0/metadata/en-GB/description.txt:53` — `Privacy Policy: https://termexapp.eu/privacy/`
- `marketing/app-store/v4.0.0/metadata/en-GB/description.txt:54` — `Terms of Use (EULA): https://termexapp.eu/terms/`
- `marketing/app-store/v4.0.1/metadata/en-GB/description.txt:53` — `Privacy Policy: https://termexapp.eu/privacy/`
- `marketing/app-store/v4.0.1/metadata/en-GB/description.txt:54` — `Terms of Use (EULA): https://termexapp.eu/terms/`
- `marketing/app-store/v4.1/metadata/en-GB/description.txt:53` — `Privacy Policy: https://termexapp.eu/privacy/`
- `marketing/app-store/v4.1/metadata/en-GB/description.txt:54` — `Terms of Use (EULA): https://termexapp.eu/terms/`
- `marketing/app-store/v5.0/metadata/en-GB/description.txt:53` — `Privacy Policy: https://termexapp.eu/privacy/`
- `marketing/app-store/v5.0/metadata/en-GB/description.txt:54` — `Terms of Use (EULA): https://termexapp.eu/terms/`
- `marketing/app-store/v6.0/metadata/en-GB/description.txt:55` — `Privacy Policy: https://termexapp.eu/privacy/`
- `marketing/app-store/v6.0/metadata/en-GB/description.txt:56` — `Terms of Use (EULA): https://termexapp.eu/terms/`
- `scripts/sync_app_store_metadata.sh:46` — `privacy_policy_url="${TERMEX_PRIVACY_POLICY_URL:-https://termexapp.eu/privacy/}"`
- `scripts/sync_app_store_metadata.sh:47` — `marketing_url="${TERMEX_MARKETING_URL:-https://termexapp.eu/}"`
- `scripts/sync_app_store_metadata.sh:48` — `support_url="${TERMEX_SUPPORT_URL:-https://termexapp.eu/}"`
