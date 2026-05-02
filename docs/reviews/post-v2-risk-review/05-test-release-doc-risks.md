# Test, Release, and Doc Residual Risks

Baseline: post-remediation dirty worktree on 2026-05-01.

## Medium

### Release workflow now requires explicit Apple and dSYM evidence inputs

Severity: Medium

Risk: The Sentry release workflow now runs by manual dispatch only and requires explicit Apple and dSYM evidence URLs, but evidence is still declarative text input rather than a hard dependency on a CI Apple archive job.

Evidence:

- The workflow now validates `release_tag`, `app_store_build`, `apple_release_evidence_url`, and `dsym_evidence_url`.
- The workflow validates the release tag exists and matches the release metadata file.

Why it matters: Human error in manual evidence fields can still cause Sentry release metadata drift.

Fix signal: Add a dedicated Apple archive/upload workflow and make Sentry release depend on that workflow artifact directly.

Verification: Dispatch without evidence inputs should fail; dispatch with valid inputs should succeed and produce a summary.

## Medium

### Feature gate still depends on local QEMU fixture assets

Severity: Medium

Risk: The full gate now starts and preflights VMs, but it still depends on local QEMU, VM disks, seed ISOs, keys, and login data being present.

Evidence:

- The gate starts requested VMs before live UI.
- `scripts/preflight_vm_fixtures.sh` now validates fixture directories, login schema, key/cert paths, and optional SSH reachability.
- `scripts/bootstrap_vm_fixtures.sh` now provides one command to preflight, start requested VMs, and verify SSH reachability.
- Missing fixture assets would still stop the gate before app code runs.

Why it matters: A clean machine without fixture assets can still fail in setup, even if app code is good.

Fix signal: Keep preflight/bootstrap as the first step in gate scripts and document fixture root overrides for clean machines.

Verification: Run the gate on a clean fixture directory and assert setup errors name the missing fixture dependency.

### Derived-data isolation can still drift in ad hoc docs

Severity: Low

Risk: The Termex full gate and VM matrix now use a project-scoped derived-data path by default, but ad hoc xcodebuild commands can still use the shared build root and hit unrelated locks.

Evidence:

- The VM matrix first failed with a build database lock from another project.
- Rerunning with isolated derived data completed the four-VM UI matrix.
- The scripts now default to a Termex-specific derived-data path.
- The runbook now explicitly requires isolated derived-data flags for manual xcodebuild commands.

Why it matters: Manual commands copied from older docs can still produce noisy infrastructure failures.

Fix signal: Standardize docs and runbooks on the script entry points or include the isolated derived-data flag in manual commands.

Verification: Search docs for raw xcodebuild examples that omit the isolated derived-data path.
