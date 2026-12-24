# Security Policy

## Scope

Termex is an iOS SSH client with terminal sessions, SFTP transfer, tmux resume,
port forwarding, SOCKS5 proxying, agent forwarding, and optional Mosh support.
The main security boundaries are remote-server identity, authentication
material, local application data, archive import, and network routing.

The source currently stores private keys, passwords, and passphrases in the
device Keychain. Server metadata can remain local or, when the user selects
Apple-only sync, use CloudKit. This includes snippets, startup commands and environment
variables, which users should keep free of secrets. The implementation also contains optional
DNS-over-HTTPS SSHFP lookup, which sends the configured host name to its
resolver when that feature is enabled. This policy describes intended controls;
it is not a security audit or a statement of data-retention terms.

## Security expectations

- A connection must validate its host key. A new key requires user trust, and a changed trusted key must not be silently accepted.
- Secret material must not be stored in SwiftData, diagnostics, logs, or syncable metadata.
- Archive import must authenticate and validate its contents before applying them.
- Forwarding, SOCKS5, SFTP, agent forwarding, and jump-host routing must not bypass the host-key or authentication boundary.
- Diagnostics and crash reports stay on the device until the user shares them, and transfer notifications are local. Do not add external crash telemetry.
- Anonymous usage counts go to Magrathean's own statistics server. They must never contain host names, user names, commands, keys or identifiers.

## Reporting a vulnerability

Do not open a public issue, discussion or pull request for a suspected vulnerability.

Report vulnerabilities to [contact@magrathean.uk](mailto:contact@magrathean.uk?subject=SECURITY%3A%20Termex).
Include the affected version or commit, platform, topology, reproduction steps,
impact, and redacted evidence. Do not include credentials, private keys,
database dumps, signing certificates, or public exploit details.

## Good-faith research

Magrathean will not pursue a good-faith researcher for security disclosures that:
- Target non-production test systems or researcher-owned environments;
- Avoid persistence, destructive changes, denial of service, and access to personal or customer data;
- Report promptly and permit reasonable time for remediation;
- Do not condition non-disclosure on financial compensation.

We recognise good-faith security research only against your own installation of Termex and servers that you own or are authorised to test. Testing anyone else's system, account or data, or a third-party service, is not authorised by this policy and is not covered by it.

## Excluded Conduct

No safe harbour covers phishing, credential stuffing, accessing private production infrastructure, large-scale scanning, denial of service, or unlawful conduct.

## Reportable findings

Report weaknesses with realistic reachability and impact, including host-key
validation bypasses, disclosure or loss of credentials or archives, unsafe
import handling, unauthorised routing through forwarding features, or data sent
outside the stated boundaries. Include the relevant feature setting and whether
the target system was researcher-owned or authorised.
