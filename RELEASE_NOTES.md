# Release Notes

## 1.1.1

- SSH sessions now survive in-app navigation, so you can leave a connection and return to the same terminal state.
- Improved recovery after short backgrounding with automatic session resume and reconnect handling.
- Added session restore after relaunch, including retained workspace state for active connections.
- Added a Connection Report view with resolved host, authentication, proxy, and last-error details for troubleshooting.
- Improved SSH setup and runtime diagnostics for passwords, keys, SSH config imports, known hosts, and transient network failures.
