# Live UI Tests

Use this when a real VM is available.

## One VM

```bash
TERMEX_TEST_TARGET_HOST=192.0.2.10 \
TERMEX_TEST_PROVISION_USER=ubuntu \
bash scripts/prepare_live_ssh_ui_fixture.sh

bash scripts/run_live_ui_tests.sh
```

This creates three VM users:

- `termexkey` for normal key auth.
- `termexpass` for password auth.
- `termexcert` for OpenSSH certificate auth.

The script generates an Ed25519 key, a password, a user CA, a signed OpenSSH user certificate, configures `TrustedUserCAKeys`, enables password auth and SSH forwarding, installs `tmux` when possible, and writes `/tmp/termex-ui-test-config.plist`.

## Two VMs

```bash
TERMEX_TEST_TARGET_HOST=192.0.2.10 \
TERMEX_TEST_JUMP_HOST=192.0.2.11 \
TERMEX_TEST_PROVISION_USER=ubuntu \
bash scripts/prepare_live_ssh_ui_fixture.sh

TERMEX_UI_TEST_SET=full bash scripts/run_live_ui_tests.sh
```

The jump-host test is skipped unless `TERMEX_TEST_JUMP_HOST` is provided.

## Test Sets

- `TERMEX_UI_TEST_SET=smoke` runs key connect, password connect, bad password, and theme picker.
- `TERMEX_UI_TEST_SET=full` also runs slow trust, tmux, relaunch restore, certificate auth, jump host, and port forwarding.
