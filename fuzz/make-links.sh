#!/usr/bin/env bash
# Recreates the symlinks under fuzz/Sources that point at unchanged product sources (they are also committed).
set -euo pipefail
cd "$(dirname "$0")/Sources"
ln -sfn ../../Packages/swift-nio-ssh/Sources/NIOSSH NIOSSH
ln -sfn ../../Packages/SSHHybridKEX/Sources/SSHHybridKEX SSHHybridKEX
ln -sfn ../../Packages/SSHCore/Sources/CBcrypt CBcrypt
mkdir -p SSHKeyParse
for f in OpenSSHKeyParser RSAKeySupport BcryptKDF; do
  ln -sfn "../../../Packages/SSHCore/Sources/SSHCore/$f.swift" "SSHKeyParse/$f.swift"
done
