#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TERMEX_VM_ROOT="${TERMEX_VM_ROOT:-/Users/bolyki/dev/test/termex-vms}"
VM_LIST="${TERMEX_VM_LIST:-debian fedora alma opensuse}"
START_VMS="${TERMEX_BOOTSTRAP_START_VMS:-1}"
VERIFY_PORTS="${TERMEX_BOOTSTRAP_VERIFY_PORTS:-1}"

cd "$ROOT"

echo "==> Fixture preflight (assets)"
TERMEX_VM_ROOT="$TERMEX_VM_ROOT" \
TERMEX_VM_LIST="$VM_LIST" \
TERMEX_VM_PREFLIGHT_REQUIRE_START_SCRIPT="$START_VMS" \
TERMEX_VM_PREFLIGHT_REQUIRE_PORTS=0 \
scripts/preflight_vm_fixtures.sh

if [[ "$START_VMS" == "1" ]]; then
  echo "==> Starting requested VMs"
  for vm in $VM_LIST; do
    "$TERMEX_VM_ROOT/bin/start_vm.sh" "$vm"
  done
fi

if [[ "$VERIFY_PORTS" == "1" ]]; then
  echo "==> Fixture preflight (SSH reachability)"
  TERMEX_VM_ROOT="$TERMEX_VM_ROOT" \
  TERMEX_VM_LIST="$VM_LIST" \
  TERMEX_VM_PREFLIGHT_REQUIRE_START_SCRIPT=0 \
  TERMEX_VM_PREFLIGHT_REQUIRE_PORTS=1 \
  scripts/preflight_vm_fixtures.sh
fi

echo "==> VM fixture bootstrap complete"
