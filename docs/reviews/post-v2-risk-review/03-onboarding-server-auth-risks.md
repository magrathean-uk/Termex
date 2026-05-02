# Onboarding and Server Auth Residual Risks

Baseline: post-remediation dirty worktree on 2026-05-01.

## Medium

### UI tests use a simulated SSH probe failure path

Severity: Medium

Risk: One optional connection-test UI path now uses a test-only simulated failure flag to avoid long live socket waits.

Evidence:

- The focused UI test passed with the fast probe failure launch argument.
- Live VM UI matrix still covers real SSH success paths.

Why it matters: The optional failure path proves UI state handling, not real transport error classification.

Fix signal: Add a lower-level transport test for refused connection classification, and keep the UI test focused on button state.

Verification: Run one app/unit test that injects a real failing transport error and asserts user-facing copy.

## Low

### Demo screenshot flow bypasses the final onboarding save action

Severity: Low

Risk: The marketing screenshot flow captures onboarding screens, then launches a seeded demo-root state for root screenshots instead of depending on the onboarding footer action.

Evidence:

- The screenshot test passed after using deterministic demo-root bootstrap.

Why it matters: Screenshots are stable, but they no longer prove that the final onboarding CTA transitions into root.

Fix signal: Keep the screenshot test deterministic, but cover final onboarding CTA transition in a separate UI test.

Verification: Add or keep a non-screenshot UI test that taps the finish CTA and asserts root appears.
