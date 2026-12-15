# Termex fuzz harnesses (libFuzzer + AddressSanitizer, Swift 6.4 on Linux)

Coverage-guided harnesses for the parser code that handles bytes from the network or from untrusted files. They live
only under `fuzz/`; the app does not depend on them and **no product source is modified**.

## Targets

| Target | Code under test | Oracles beyond "no trap" | Caps |
|---|---|---|---|
| `ssh-packet` | `NIOSSH.SSHPacketParser`: version exchange, banner preamble, cleartext packets, the encrypted state machine (identity protection with a 0-15 byte MAC, and real AES-128-GCM with harness-sealed records so authenticated decryption succeeds, plus raw GCM garbage), chunked delivery | sequence number advances exactly once per packet and never for the version line; every error path must throw rather than trap | input 64 KiB, 4096 packets per input, 512 sealed records |
| `ssh-message` | `ByteBuffer.readSSHMessage` for all 40 message types, `readSSHHostKey`, `readSSHSignature` (ed25519, ecdsa-nistp256/384/521, rsa) | round trip: decode(write(m)) == m, for every writable message (user-auth requests with unknown key types and unknown channel requests are skipped, the product `preconditionFailure`s on writing them) | input 64 KiB |
| `ssh-kex` | `SSHKeyExchangeStateMachine` as client or server with attacker KEXINIT and KEX_ECDH_REPLY / KEX_ECDH_INIT: negotiation of kex, host key, cipher, MAC, the client host-key consistency check, curve25519 / NIST ECDH / hybrid `mlkem768x25519-sha256` payload validation, exchange hash, signature verification | none beyond "no trap"; the handshake can never complete on fuzz data (signature check) | input 16 KiB |
| `ssh-hybrid-kex` | `SSHHybridKEX`: `MLKEM768X25519.respond/Client.finish`, FIPS 203 canonical-encoding check, X25519 low-order rejection, `SSHKeySchedule` exchange hash and key derivation | honest exchange agrees on the secret, a `Client` cannot finish twice, derived keys are prefix-extensible (RFC 4253 7.2), wrong field lengths are rejected, derivation never accepts negative length | derive length at most 1024 bytes, input 8 KiB |
| `openssh-key` | `OpenSSHPrivateKeyParser` (SSHCore) with `BcryptKDF` and C `bcrypt_pbkdf` (CBcrypt), `RSAKeySupport`: ed25519, ecdsa, rsa, sk-ed25519 containers, encrypted and not | `parse` without passphrase succeeds only if `isEncrypted == false`; `parse` success implies a non-empty `parseKeyVariants`; String and Data entry points agree | **bcrypt rounds clamped to 2** (see below), input 8 KiB, no RSA signing |
| `terminal-utf8` | `TerminalKit.UTF8StreamDecoder`, `ANSITextSanitizer`, `PasteSanitizer`, `BracketedPaste`, `TerminalPaste`, `TerminalLinkPolicy` | decoding is independent of chunking, output is valid UTF-8 and the identity on valid input, sanitiser output has no ESC and is idempotent, a paste can never contain the bracket-end sequence, link policy only opens http(s) | input 64 KiB |
| `terminal-osc7` | `TerminalKit.OSC7Parser` | result independent of chunking, cwd never longer than the 4096 byte OSC buffer, a second feed never clears the cwd | input 64 KiB |

| `mosh-terminal` | C++: upstream mosh 1.4.0 terminal emulator (UTF-8 parser, VT state machine, `Framebuffer`), `Display::new_frame`, SSP `Complete::diff_from` / `apply_string`, resize | ASan only by default; `MOSH_FUZZ_STRICT=1` adds a replica check (see Mosh) | input 64 KiB, terminal at most 200x100 |
| `mosh-fragment` | C++: `Fragment` parse, `FragmentAssembly`, `Fragmenter` round trip, zlib decompression, protobuf `Instruction` / `HostMessage` / `UserMessage`, host and user message appliers | Fragment to string to Fragment is the identity; a fragmented `Instruction` reassembles to the same bytes in any order | input 64 KiB |

`MoshCore` itself has no Swift datagram decoder to fuzz (it only wraps the prebuilt blink `mosh` xcframework), so the two mosh
targets are C++ harnesses over the upstream sources of the same version. See "Mosh" below.

### Product bug found while building the harnesses

`OpenSSHPrivateKeyParser.parseHeader` calls `publicKeys.reserveCapacity(Int(numberOfKeys))` with the attacker-controlled
uint32 key count from the key file. A 4-byte count of 0xffffffff in an otherwise tiny file asks for tens of GB and kills the
process with out-of-memory; it is reachable from `isEncrypted`, so merely importing or previewing a hostile key file is enough.
Repro: `fuzz/crashes-smoke/openssh-key-oom.bin`. Not fixed here (no product edits); the harness skips envelopes that claim more
than 4096 keys so the target keeps running. Suggested fix: bound the count by the remaining bytes, or drop the reservation.

### Bcrypt cap

The product does not bound the `rounds` field of an OpenSSH key's bcrypt KDF options, so one tiny hostile key file asks the
parser for up to 2^32 rounds (a hang on import). Left uncapped, the target would measure bcrypt speed. The harness decodes the
envelope and rewrites any `rounds > 2` to `2` before calling the parser; keys with rounds 0-2 are passed through untouched.
The missing product-side bound is worth a separate ticket (not changed here: no product code edits for the fuzzer).

## How the unchanged sources build on Linux

`Package.swift` here is a fuzz-only package. `make-links.sh` (run by `hostman-build.sh`, symlinks are not committed) points
`Sources/NIOSSH`, `Sources/SSHHybridKEX`, `Sources/CBcrypt` and three files of `SSHCore`
(`OpenSSHKeyParser`, `RSAKeySupport`, `BcryptKDF`) at the files under `Packages/`, because SwiftPM refuses paths outside its
root. Two build-time differences from the app, neither a product change:

* every module is compiled with `-enable-testing`, so the harnesses can `@testable import NIOSSH` (`SSHPacketParser` and
  `SSHMessage` are internal);
* `Sources/CryptoKit` is a fuzz-only module that re-exports swift-crypto and supplies `memset_s`. The ML-KEM-768 + X25519
  code (`SSHHybridKEX`, `NIOSSH/HybridKeyExchange.swift`) is guarded by `#if canImport(CryptoKit)`, which is false on Linux
  without it, so the shim is what makes the hybrid exchange fuzzable at all. Note the algorithms come from swift-crypto
  (BoringSSL), not Apple CryptoKit; the product logic around them (field checks, framing, key schedule) is the real code.

Product-code changes: **none**.

Everything is built `-c release` with `-Xswiftc -sanitize=fuzzer,address` (all Swift modules incl. swift-nio and
swift-crypto), CBcrypt with `-fsanitize=fuzzer-no-link,address`. SwiftPM needs github.com once to fetch swift-nio,
swift-crypto and swift-atomics (`Package.resolved` pins them); after that, `FUZZ_SWIFTPM_CACHE` plus `$FZ/build` rebuild offline.

## Build, smoke, reproduce

```
# on hm-build-2 (x86_64), from a small synced repo containing fuzz/ and the Packages above (see stage notes in the job record)
hostman-run fuzz-termex --src <stage> -- bash fuzz/hostman-build.sh            # binaries in /work/fuzz-termex/bin/<target>
hostman-run fuzz-termex --src <stage> -- bash fuzz/smoke.sh                     # 60 s per target, CPUs 0-1, seeds + dictionary

# reproduce a crash file
/work/fuzz-termex/bin/ssh-packet /path/to/crash-<hash>                          # prints the ASan / fatalError trace
/work/fuzz-termex/bin/ssh-packet -runs=1 /path/to/crash-<hash>
# minimise
/work/fuzz-termex/bin/ssh-packet -minimize_crash=1 -runs=10000 /path/to/crash-<hash>
```

A manual run: `bin/<target> -max_len=<campaign.tsv> -timeout=<s> -rss_limit_mb=<mb> -dict=fuzz/dicts/<target>.dict corpus/ fuzz/seeds/<target>`.
`fuzz/campaign.tsv` holds `target workers max_len timeout_s rss_mb`. `workers` are relative weights summing to 8 (the SSH
packet/KEX/message targets carry 5 of 8); `0` means built and smoke-tested but not scheduled by default (`terminal-osc7`, a
very small parser, and `mosh-fragment`), raise it by taking from another row if a run has spare slots.
`smoke.sh` and `hostman-build.sh` cover all nine targets; the two mosh targets are built by `fuzz/mosh/build-mosh.sh`
(called from `hostman-build.sh`, skip with `FUZZ_MOSH=0`).

Seeds: `fuzz/seedgen.py` (python 3 + ssh-keygen; throwaway keys, nothing real) writes seeds for the pure-bytes targets from the
RFC message layouts and the shapes in the repository tests; `fuzz/build-seedgen.sh` builds the Swift `seedgen` tool that
writes the ML-KEM-dependent seeds (`ssh-hybrid-kex`, hybrid `ssh-kex`) from real throwaway ML-KEM/X25519 keys.
Both outputs are committed under `fuzz/seeds/`.

## aarch64 (AIRR Isambard-AI) in a container

Harness code is architecture-neutral. Use the official multi-arch Swift image, same release as the Linux/x86_64 smoke:

```
apptainer build termex-fuzz.sif fuzz/apptainer.def          # From: swift:6.4.3-noble  (or: podman build -f fuzz/Containerfile)
apptainer exec --bind "$SRC:/src" --bind "$FZ:/fz" termex-fuzz.sif env FZ=/fz HOSTMAN_JOBS=32 bash /src/fuzz/hostman-build.sh
```

`hostman-build.sh` uses the `swiftc` already on `PATH` when it is Swift 6.2 or newer (the container), and otherwise installs
the swift.org toolchain for the host architecture (`install-toolchain.sh`, signature-checked) into `/work/fuzz-swift-toolchain`.
`taskset` comes from util-linux in the image. Build once on a node with internet access; run anywhere the image is.

## Mosh

`Packages/MoshCore/Sources/MoshCoreBridge` wraps a binary xcframework (blink's `mosh-apple` v1.4.0 plus Protobuf C). The datagram
path (AES-OCB framing, fragment reassembly, zlib, protobuf `Instruction`, terminal state sync) is C++ inside that binary, so it
is not harnessable from Swift. `fuzz/mosh/` builds the upstream mosh 1.4.0 sources (downloaded and sha256-checked by
`build-mosh.sh`, config in `fuzz/mosh/config.h`, `-DNDEBUG` as in the shipped library, no autotools) with clang, ASan and
libFuzzer. Needs `protoc`, `libprotobuf-dev`, `zlib1g-dev`, `libncurses-dev` and a UTF-8 locale (`C.UTF-8`, set by the harness
like `mosh-client` does); the Containerfile and `apptainer.def` include them. Seeds come from `fuzz/mosh/mkseeds.py`.

Not covered: the AES-OCB packet layer (a forged datagram fails authentication, so no input gets past it) and the network and
timing code. Some fatal checks in upstream are by design on authenticated data (`Fragment` needs 10 bytes, `get_assembly` and
`apply_string` abort on a malformed body), so `mosh-fragment` pre-checks those inputs and only exercises the code after them.

`mosh-terminal` findings, kept as repros in `fuzz/crashes-smoke/`: the replica produced by `diff_from` / `apply_string` is not
always identical to the source terminal. Seen on a 2x2 screen (cursor one column off, a cell after insert/delete sequences),
with non-ASCII input in the last column, and on a 24-bit background colour plus reverse index sequence at 28x51. These are
display-fidelity edge cases without a memory-safety impact that I did not root-cause, so the equality oracle is off by default
and `MOSH_FUZZ_STRICT=1` turns it back on (ASCII input, screens of at least 10x5) for anyone who wants to chase them.

## Known-crash guards (`FUZZ_STRICT`)
Product crashes that are already written up must not eat campaign cores, so each is guarded in the harness, on by
default. `FUZZ_STRICT=1` in the environment switches the guards off to reproduce the crash. Product code is untouched.

| Guard | Harness | Default | `FUZZ_STRICT=1` | Repro |
|---|---|---|---|---|
| OpenSSH key count: `OpenSSHPrivateKeyParser.parseHeader` calls `reserveCapacity(Int(numberOfKeys))` with the attacker's uint32 (85 GB malloc, abort) | `openssh-key` | inputs claiming more than 4096 keys are skipped | not skipped | `crashes-smoke/openssh-key-oom.bin` |
| IPv6 zone id: a channel open with an originator address such as `::%1` does not satisfy `decode(write(m)) == m` | `ssh-message` | a mismatch is tolerated when the message mentions `%` | fatal | `crashes-smoke/ssh-message-ipv6-zone-id.bin` (first prefix byte selects the decoder) |

The bcrypt rounds clamp (rounds above 2 become 2) stays on under `FUZZ_STRICT=1`: the product has no cap, an unclamped key hangs
for days and is not a parser finding. `MOSH_FUZZ_STRICT=1` still switches the mosh-terminal equality oracle on.
All guards are also listed in `/Users/bolyki/dev/records/fuzzing/KNOWN-CRASHES.md`.
