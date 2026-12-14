# Termex

Termex is an iOS terminal client. The app may disconnect while the user's tmux session continues. Distinguish transient connection state, the persistent server session and restored app state. A UI restart must never silently discard an existing session.

Use the affected local package under `Packages/` for the smallest check. For configuration changes use `swift test --package-path Packages/ConfigKit --force-resolved-versions`. Keep the committed dependency revisions. Offline runs need those revisions in the SwiftPM cache. Keep vendored dependencies and their notices separate from application edits.

Use the shared `Termex (Dev)` scheme for local app checks. Choose a simulator available on the Mac, route build output outside the checkout and check the exact screen or restoration path affected. Keep user sessions, real endpoints, terminal contents and private transfer data out of fixtures.

The feature suite, live UI tests, VM matrix and release scripts have different side effects. Inspect their prerequisites in `docs/development/runbook.md` before using one. Obtain separate authority for a live target, signing or a store change.
