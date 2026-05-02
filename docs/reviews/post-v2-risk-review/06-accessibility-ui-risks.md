# Accessibility and UI Residual Risks

Baseline: post-remediation dirty worktree on 2026-05-01.

## Low

### Transfer progress accessibility now has dedicated actionable UI coverage

Severity: Low

Risk: The transfer progress strip accessibility metadata can still regress during UI refactors, but there is now a dedicated UI test for discoverability and action.

Evidence:

- `TermexUITests.testTransferProgressAccessibilityOpensDetailsWhenSeeded` asserts the progress control exists, has the expected label, and opens Transfers when activated.
- Focused run passed on 2026-05-02.

Why it matters: Accessibility action regressions are now caught by a narrow UI test rather than broad smoke coverage.

Fix signal: Keep this test in the targeted UI lane and add trait/hint assertions if XCTest gains stable APIs for those fields.

Verification: Run the focused UI test in pre-merge checks with seeded transfers.
