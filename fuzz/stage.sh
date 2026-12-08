#!/usr/bin/env bash
# Builds the small git repo that hostman-run ships to the box (--src). Usage: fuzz/stage.sh <stage-dir>
# Copies only what the fuzz build needs from the worktree: fuzz/ and the four packages whose sources it compiles.
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STAGE="${1:?usage: stage.sh <stage-dir>}"
mkdir -p "$STAGE"
rsync -a --delete --exclude .git --exclude .build --exclude '.swiftpm' --exclude hostman-results \
  "$REPO/fuzz/" "$STAGE/fuzz/"
for p in swift-nio-ssh SSHHybridKEX TerminalKit; do
  mkdir -p "$STAGE/Packages/$p"
  rsync -a --delete --exclude .git --exclude .build --exclude Tests --exclude Docs.docc "$REPO/Packages/$p/" "$STAGE/Packages/$p/"
done
mkdir -p "$STAGE/Packages/SSHCore/Sources"
rsync -a --delete "$REPO/Packages/SSHCore/Sources/CBcrypt/" "$STAGE/Packages/SSHCore/Sources/CBcrypt/"
mkdir -p "$STAGE/Packages/SSHCore/Sources/SSHCore"
for f in OpenSSHKeyParser RSAKeySupport BcryptKDF; do
  cp "$REPO/Packages/SSHCore/Sources/SSHCore/$f.swift" "$STAGE/Packages/SSHCore/Sources/SSHCore/$f.swift"
done
cd "$STAGE"
[ -d .git ] || git init -q
git add -A
git -c user.name=fuzz-stage -c user.email=fuzz-stage@localhost commit -q --allow-empty -m "stage $(date -u +%Y%m%dT%H%M%SZ)"
git log --oneline | head -1
